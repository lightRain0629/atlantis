# Manual exchange rates (ManualExchangeRate). They convert amounts for every
# family on the instance, like provider rates, so only users who manage the
# instance's settings change them.
class Settings::ExchangeRatesController < ApplicationController
  guard_feature unless: -> { self_hosted? }

  before_action :require_instance_settings_manager!
  before_action :set_manual_exchange_rate, only: %i[edit update destroy]

  def index
    @breadcrumbs = [
      [ t("breadcrumbs.home"), root_path ],
      [ t(".title"), nil ]
    ]
    @rates_by_pair = ManualExchangeRate.chronological.group_by { |rate| [ rate.from_currency, rate.to_currency ].sort }.sort.to_h

    # Only the index: the dialogs load into the application layout's modal frame.
    render layout: "settings"
  end

  def new
    from_currency = params[:from_currency].presence || "USD"
    @manual_exchange_rate = ManualExchangeRate.new(
      from_currency: from_currency,
      to_currency: params[:to_currency].presence || default_to_currency(from_currency),
      date: Date.current
    )
  end

  def create
    @manual_exchange_rate = ManualExchangeRate.new(manual_exchange_rate_params)

    if @manual_exchange_rate.save
      redirect_to_index t(".created")
    else
      render :new, formats: [ :html ], status: :unprocessable_entity
    end
  end

  def edit
  end

  def update
    if @manual_exchange_rate.update(manual_exchange_rate_params)
      redirect_to_index t(".updated")
    else
      render :edit, formats: [ :html ], status: :unprocessable_entity
    end
  end

  def destroy
    @manual_exchange_rate.destroy!
    redirect_to settings_exchange_rates_path, notice: t(".deleted")
  end

  private
    def require_instance_settings_manager!
      return if Current.user&.manages_instance_settings?

      respond_to do |format|
        format.html { redirect_to accounts_path, alert: t("settings.exchange_rates.not_authorized") }
        format.any { head :forbidden }
      end
    end

    # The family's currency or one of its accounts', never the "from" side.
    # With none left, the form asks for one.
    def default_to_currency(from_currency)
      ([ Current.family.currency ] + Current.family.accounts.visible.distinct.order(:currency).pluck(:currency))
        .compact.find { |currency| currency != from_currency }
    end

    def set_manual_exchange_rate
      @manual_exchange_rate = ManualExchangeRate.find(params[:id])
    end

    def manual_exchange_rate_params
      params.require(:manual_exchange_rate).permit(:from_currency, :to_currency, :date, :rate)
    end

    # The form is submitted from the modal frame, so a success reloads the page.
    def redirect_to_index(notice)
      respond_to do |format|
        format.html { redirect_to settings_exchange_rates_path, notice: notice }
        format.turbo_stream do
          flash[:notice] = notice
          render turbo_stream: turbo_stream.action(:redirect, settings_exchange_rates_path)
        end
      end
    end
end
