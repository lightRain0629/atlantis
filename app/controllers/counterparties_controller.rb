class CounterpartiesController < ApplicationController
  before_action :require_non_guest!, except: %i[index show]
  before_action :set_counterparty, only: %i[show edit update destroy]

  def index
    scope = Current.family.counterparties.alphabetically
    scope = scope.search(params[:q]) if params[:q].is_a?(String) && params[:q].strip.present?
    @counterparties = scope
    @balances = Counterparty.balances_by_counterparty(accessible_accounts.where(counterparty_id: @counterparties.select(:id)))
  end

  def show
    debt_accounts = accessible_accounts.where(counterparty_id: @counterparty.id)
    @balances = @counterparty.current_balances(accounts: debt_accounts)
    @pagy, @entries = pagy(
      Current.family.entries.where(account_id: debt_accounts.visible.select(:id), entryable_type: "Transaction")
        .includes(:account, entryable: {
          transfer_as_inflow: { outflow_transaction: { entry: :account } },
          transfer_as_outflow: { inflow_transaction: { entry: :account } }
        })
        .reverse_chronological,
      limit: safe_per_page(30)
    )
    @breadcrumbs = [ [ t("breadcrumbs.home"), root_path ], [ t("breadcrumbs.counterparties"), counterparties_path ], [ @counterparty.name, nil ] ]
  end

  def new
    @counterparty = Current.family.counterparties.build
  end

  def create
    @counterparty = Current.family.counterparties.build(counterparty_params)

    if @counterparty.save
      redirect_to counterparty_path(@counterparty), notice: t(".success")
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit
  end

  def update
    if @counterparty.update(counterparty_params)
      redirect_to counterparty_path(@counterparty), notice: t(".success")
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    if @counterparty.destroy
      redirect_to counterparties_path, notice: t(".success")
    else
      redirect_to counterparty_path(@counterparty), alert: t(".has_accounts")
    end
  end

  private
    def set_counterparty
      @counterparty = Current.family.counterparties.find(params[:id])
    end

    def counterparty_params
      params.require(:counterparty).permit(:name, :aliases_text, :notes)
    end
end
