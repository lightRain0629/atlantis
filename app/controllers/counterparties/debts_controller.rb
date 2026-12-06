class Counterparties::DebtsController < ApplicationController
  include CounterpartyDebtActions

  def new
    currency = params[:currency].presence || Current.family.currency
    @form = Counterparty::DebtForm.new(
      kind: params[:kind].presence_in(Counterparty::DebtRecorder::KINDS) || "lend",
      currency: currency,
      cash_account_id: default_cash_account(currency)&.id,
      date: Date.current,
      idempotency_key: SecureRandom.uuid
    )
  end

  def create
    @form = Counterparty::DebtForm.new(debt_form_params)
    submit_debt_form(t(".success"))
  end
end
