# frozen_string_literal: true

# Contract: docs/personal/capture-api.md
class Api::V1::CapturesController < Api::V1::BaseController
  include Pagy::Backend

  MAX_TEXT_LENGTH = 10_000
  MAX_CLIENT_REF_LENGTH = 255

  before_action :ensure_read_scope, only: %i[index show context]
  before_action :ensure_write_scope, except: %i[index show context]
  before_action :set_capture, except: %i[index create context]

  rescue_from ActiveRecord::RecordNotFound, with: :render_not_found
  rescue_from Capture::Error, with: :render_capture_error

  def index
    scope = captures_scope.newest_first
    status = enum_filter_param(:status, Capture.statuses.keys)
    scope = scope.where(status: status) if status

    @per_page = safe_per_page_param
    @pagy, @captures = pagy(scope, page: safe_page_param, limit: @per_page)
    render :index
  end

  def show
    render :show
  end

  # What the phone's own parser needs, cached there by `version` (also the ETag).
  def context
    parse_context = Capture::ParseContext.new(family: current_resource_owner.family, user: current_resource_owner)
    return unless stale?(etag: parse_context.version)

    render_json({ version: parse_context.version }.merge(parse_context.for_device))
  end

  def create
    if params[:files].present?
      return render_json({ error: "unsupported_file_type", message: "File uploads are not supported yet" }, status: :unsupported_media_type)
    end

    error = create_param_error
    return render_validation_error(error) if error

    @capture, created = Capture.start!(
      user: current_resource_owner,
      text: params[:text],
      source: params[:source],
      mode: params[:mode],
      locale: params[:locale],
      client_ref: params[:client_ref],
      operations: device_operations_param,
      parser: params[:parser]
    )
    render :show, status: created ? :created : :ok
  end

  def update
    @capture.replace_operations!(operations_param)
    render :show
  end

  def answer
    @capture.answer!(answers_param)
    render :show
  end

  def confirm
    @capture.confirm!(params.key?(:operations) ? operations_param : nil)
    render :show
  end

  def undo
    @capture.undo!
    render :show
  end

  def destroy
    @capture.discard!
    head :no_content
  end

  private
    def ensure_write_scope
      authorize_scope!(:read_write)
    end

    def captures_scope
      current_resource_owner.captures.where(family_id: current_resource_owner.family_id)
    end

    def set_capture
      raise ActiveRecord::RecordNotFound unless valid_uuid?(params[:id])

      @capture = captures_scope.find(params[:id])
    end

    def create_param_error
      text = params[:text]
      return "text must be a string" unless text.nil? || text.is_a?(String)
      return "text is required" if text.blank?
      return "text is too long (maximum is #{MAX_TEXT_LENGTH} characters)" if text.length > MAX_TEXT_LENGTH
      return "source must be one of #{Capture::CLIENT_SOURCES.join(', ')}" if params[:source].present? && !Capture::CLIENT_SOURCES.include?(params[:source])
      return "mode must be one of #{Capture::MODES.join(', ')}" if params[:mode].present? && !Capture::MODES.include?(params[:mode])
      return "locale is not supported" if params[:locale].present? && !I18n.available_locales.map(&:to_s).include?(params[:locale])
      return "client_ref must be a string" unless params[:client_ref].nil? || params[:client_ref].is_a?(String)

      return "client_ref is too long (maximum is #{MAX_CLIENT_REF_LENGTH} characters)" if params[:client_ref].to_s.length > MAX_CLIENT_REF_LENGTH

      device_operations_error
    end

    def device_operations_error
      return "parser is only allowed with operations" if !params.key?(:operations) && params.key?(:parser)
      return unless params.key?(:operations)

      operations = params.to_unsafe_h["operations"]
      return "operations must be an array" unless operations.is_a?(Array)
      return "operations can have at most #{Capture::MAX_OPERATIONS} items" if operations.size > Capture::MAX_OPERATIONS

      "parser must be one of #{Capture::DEVICE_PARSERS.join(', ')}" unless Capture::DEVICE_PARSERS.include?(params[:parser])
    end

    # Operations the phone parsed, checked by Capture::OperationSanitizer.
    def device_operations_param
      params.to_unsafe_h["operations"] if params.key?(:operations)
    end

    # Passed through unpermitted on purpose: strong params would silently drop
    # a scalar fee, counterparty or tag_ids, and Capture::Operation keeps only
    # its known keys and reports wrong types as 422 instead.
    def operations_param
      operations = params.to_unsafe_h["operations"]
      raise Capture::InvalidError, "operations must be an array" unless operations.is_a?(Array)

      operations
    end

    def answers_param
      raise Capture::InvalidError, "answers must be an array" unless params[:answers].is_a?(Array)

      params.permit(answers: %i[question_id text]).fetch(:answers, []).map(&:to_h)
    end

    def render_not_found(_exception = nil)
      render_json({ error: "not_found", message: "The requested resource was not found" }, status: :not_found)
    end

    # Every authenticated response carries the family's daily AI allowance,
    # including ones a before_action halted or a rescue_from rendered, so it
    # wraps the whole action rather than being an after_action.
    def process_action(...)
      result = super
      set_ai_quota_headers
      result
    end

    # The family's daily AI allowance (Ai::Quota), left out while it isn't limited.
    def set_ai_quota_headers
      return unless current_resource_owner

      quota = Ai::Quota.for(current_resource_owner.family)
      return if quota.exempt?

      response.set_header("X-Ai-Quota-Remaining", quota.remaining.to_s)
      response.set_header("X-Ai-Quota-Reset", quota.resets_at.utc.iso8601)
    end

    def render_capture_error(exception)
      response.set_header("Retry-After", exception.retry_after.to_s) if exception.respond_to?(:retry_after)
      body = { error: exception.code, message: exception.message, errors: exception.errors }
      body[:details] = exception.details if exception.try(:details).present?
      render_json(body, status: exception.status)
    end
end
