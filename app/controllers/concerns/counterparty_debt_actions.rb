# Shared by the People screen's record and settle dialogs.
module CounterpartyDebtActions
  extend ActiveSupport::Concern

  included do
    before_action :require_non_guest!
    before_action :set_counterparty, :set_cash_accounts
  end

  private
    def set_counterparty
      @counterparty = Current.family.counterparties.find(params[:counterparty_id])
    end

    # Accounts money can move through: the user's writable cash, card and
    # crypto accounts, never another person's debt account.
    def set_cash_accounts
      @cash_accounts = Current.family.accounts.writable_by(Current.user).visible.without_counterparty_debts
        .where(accountable_type: %w[Depository CreditCard Crypto]).alphabetically
    end

    # Cash in the debt's currency first, then any account in that currency.
    def default_cash_account(currency)
      @cash_accounts.min_by { |account| [ account.currency == currency ? 0 : 1, account.depository? ? 0 : 1, account.name.downcase ] }
    end

    def debt_form_params
      params.fetch(:debt, {}).permit(:kind, :cash_account_id, :amount, :currency, :date, :rate, :notes, :idempotency_key)
    end

    def submit_debt_form(success_notice)
      if @form.submit(counterparty: @counterparty, accounts: @cash_accounts, user: Current.user)
        respond_to do |format|
          format.html { redirect_to counterparty_path(@counterparty), notice: success_notice }
          format.turbo_stream { render turbo_stream: turbo_stream.action(:redirect, counterparty_path(@counterparty)) }
        end
      else
        render :new, status: :unprocessable_entity
      end
    end
end
