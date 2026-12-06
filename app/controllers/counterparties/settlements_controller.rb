class Counterparties::SettlementsController < ApplicationController
  include CounterpartyDebtActions

  before_action :set_balance

  def new
    @form = Counterparty::DebtForm.new(
      kind: Counterparty::DebtForm::SETTLE,
      currency: @currency,
      amount: @balance&.net&.abs&.amount,
      cash_account_id: default_cash_account(@currency)&.id,
      date: Date.current,
      idempotency_key: SecureRandom.uuid
    )
  end

  def create
    @form = Counterparty::DebtForm.new(debt_form_params.merge(kind: Counterparty::DebtForm::SETTLE, currency: @currency))
    submit_debt_form(t(".success"))
  end

  private
    def set_balance
      @currency = params[:currency].presence || params.dig(:debt, :currency)
      @balance = @counterparty.current_balance_for(@currency, accounts: accessible_accounts.where(counterparty_id: @counterparty.id))
    end
end
