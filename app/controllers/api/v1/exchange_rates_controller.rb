# frozen_string_literal: true

# Manual exchange rates (ManualExchangeRate): the rates a user enters, each
# effective from its date until the next manual rate of the pair. They convert
# amounts for every family on the instance, so writing them takes a user who
# manages the instance's settings, as the settings page does.
class Api::V1::ExchangeRatesController < Api::V1::BaseController
  include Pagy::Backend

  before_action :ensure_read_scope, only: %i[index show]
  before_action :ensure_write_scope, only: %i[create update destroy]
  before_action :ensure_self_hosted, only: %i[create update destroy]
  before_action :reject_guest_writes!, only: %i[create update destroy]
  before_action :ensure_instance_settings_manager, only: %i[create update destroy]
  before_action :set_manual_exchange_rate, only: %i[show update destroy]
  before_action :set_filters, only: :index
  before_action :set_attributes, only: %i[create update]

  def index
    scope = ManualExchangeRate.chronological
    scope = scope.where(from_currency: @currency).or(scope.where(to_currency: @currency)) if @currency
    scope = scope.where(date: @start_date..) if @start_date
    scope = scope.where(date: ..@end_date) if @end_date

    @per_page = safe_per_page_param
    @pagy, @manual_exchange_rates = pagy(scope, page: safe_page_param, limit: @per_page)

    render :index
  end

  def show
    render :show
  end

  def create
    @manual_exchange_rate = ManualExchangeRate.new(@attributes)

    if @manual_exchange_rate.save
      render :show, status: :created
    else
      render_record_errors
    end
  end

  def update
    if @manual_exchange_rate.update(@attributes)
      render :show
    else
      render_record_errors
    end
  end

  def destroy
    @manual_exchange_rate.destroy!
    head :no_content
  end

  private
    def ensure_write_scope
      authorize_scope!(:write)
    end

    def ensure_self_hosted
      return if self_hosted?

      render_json({
        error: "self_hosted_only",
        message: "Exchange rates are shared across families, so managing them is only available on self-hosted instances"
      }, status: :forbidden)
    end

    def ensure_instance_settings_manager
      return if current_resource_owner&.manages_instance_settings?

      render_json({ error: "forbidden", message: "Only users who manage this instance's settings can manage exchange rates" }, status: :forbidden)
    end

    def set_manual_exchange_rate
      raise ActiveRecord::RecordNotFound, "Exchange rate not found" unless valid_uuid?(params[:id])

      @manual_exchange_rate = ManualExchangeRate.find(params[:id])
    end

    def set_filters
      @currency = string_filter_param(:currency)&.upcase
      @start_date = date_filter_param(:start_date)
      @end_date = date_filter_param(:end_date)
    end

    # Dates and rates are parsed strictly: the model would read an invalid
    # date as blank and "12abc" as 12.
    def set_attributes
      raw = params.require(:exchange_rate).permit(:from_currency, :to_currency, :date, :rate).to_h.symbolize_keys
      errors = []

      if raw.key?(:date)
        raw[:date] = parse_date(raw[:date])
        errors << "date must be a date in YYYY-MM-DD format" unless raw[:date]
      end

      if raw.key?(:rate)
        raw[:rate] = parse_decimal(raw[:rate])
        errors << "rate must be a number" unless raw[:rate]
      end

      return render_validation_error("Exchange rate is invalid", errors) if errors.any?

      @attributes = raw
    end

    def render_record_errors
      render_validation_error("Exchange rate could not be saved", @manual_exchange_rate.errors.full_messages)
    end
end
