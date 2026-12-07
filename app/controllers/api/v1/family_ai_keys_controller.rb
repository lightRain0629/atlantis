# frozen_string_literal: true

# The family's own AI key (FamilyAiKey), for family admins. The key itself is
# never returned, only its last 4 characters. Contract: docs/personal/capture-api.md
class Api::V1::FamilyAiKeysController < Api::V1::BaseController
  before_action :ensure_read_scope, only: :show
  before_action :ensure_write_scope, only: %i[update destroy]
  before_action :ensure_family_admin

  def show
    @family_ai_key = current_family.ai_key
    raise ActiveRecord::RecordNotFound, "Family AI key not found" unless @family_ai_key

    render :show
  end

  # Adds the key or replaces the saved one, after the provider accepts it.
  # A refused key changes nothing. Without api_key, a saved key keeps its key
  # and provider and only `features` (and `model`, checked again) change.
  def update
    attributes = params.require(:family_ai_key).permit(:provider, :api_key, :model, features: [])
    @family_ai_key = current_family.ai_key || current_family.build_ai_key
    created = @family_ai_key.new_record?

    if attributes[:api_key].present?
      @family_ai_key.assign_attributes(provider: attributes[:provider], api_key: attributes[:api_key], model: attributes[:model])
    elsif created || (attributes[:provider].present? && attributes[:provider] != @family_ai_key.provider)
      return render_validation_error("Family AI key is invalid", [ "api_key is required" ])
    elsif attributes.key?(:model)
      @family_ai_key.model = attributes[:model]
    end
    @family_ai_key.features = attributes[:features] if attributes.key?(:features)

    if @family_ai_key.verify_and_save
      render :show, status: created ? :created : :ok
    else
      render_validation_error("Family AI key could not be saved", @family_ai_key.errors.full_messages)
    end
  end

  def destroy
    current_family.ai_key&.destroy!
    head :no_content
  end

  private
    def ensure_write_scope
      authorize_scope!(:write)
    end

    def ensure_family_admin
      return if current_resource_owner&.admin?

      render_json({ error: "forbidden", message: "Only family admins can manage the family's AI key" }, status: :forbidden)
    end

    def current_family
      current_resource_owner.family
    end
end
