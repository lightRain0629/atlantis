# What a person and the family owe each other, per currency.
module Counterparty::Balances
  extend ActiveSupport::Concern

  Balance = Data.define(:currency, :owed_to_me, :i_owe) do
    # Positive: they owe the family. Negative: the family owes them.
    def net
      owed_to_me - i_owe
    end

    def settled?
      net.zero?
    end

    # Both sides owe each other something, so settling nets them first.
    def offsettable
      [ owed_to_me, i_owe ].min.then { |amount| amount.positive? ? amount : Money.new(0, currency) }
    end
  end

  class_methods do
    # { counterparty_id => [Balance, ...] } from the debt accounts' synced
    # balances, over the given accounts, so a caller can limit them to the
    # accounts its user may see. Cheap enough for a list of everyone.
    def balances_by_counterparty(accounts)
      # Through an id subquery: access scopes are DISTINCT, which would turn
      # the sum into SUM(DISTINCT balance) and merge equal balances.
      rows = Account.where(id: accounts.select(:id)).counterparty_debts.visible
        .group(:counterparty_id, :currency, :accountable_type)
        .sum(:balance)

      rows.group_by { |(counterparty_id, _, _), _| counterparty_id }.transform_values do |counterparty_rows|
        build_balances(counterparty_rows.map { |(_, currency, type), sum| [ currency, type, sum ] })
      end
    end

    # Today's balance computed from the account's entries rather than its
    # synced column, so a debt recorded a moment ago already counts.
    def current_balance(account)
      ::Balance::ForwardCalculator.new(account).calculate.last&.balance || 0
    end

    def build_balances(rows)
      rows.group_by(&:first).sort.map do |currency, currency_rows|
        sums = Hash.new(0)
        currency_rows.each { |_, type, sum| sums[type] += sum }
        Balance.new(
          currency: currency,
          owed_to_me: Money.new(sums["OtherAsset"], currency),
          i_owe: Money.new(sums["Loan"], currency)
        )
      end
    end
  end

  # Synced balances, as the accounts list shows them.
  def balances(accounts: self.accounts)
    self.class.balances_by_counterparty(accounts.where(counterparty_id: id)).fetch(id, [])
  end

  # Balances computed from entries, for a single person's page and settling.
  def current_balances(accounts: self.accounts)
    debt_accounts = Account.where(id: accounts.select(:id)).where(counterparty_id: id).visible
    self.class.build_balances(debt_accounts.map { |account| [ account.currency, account.accountable_type, self.class.current_balance(account) ] })
  end

  def current_balance_for(currency, accounts: self.accounts)
    current_balances(accounts: accounts).find { |balance| balance.currency == currency }
  end
end
