# Resyncs the accounts a manual exchange rate change can affect, from the
# first changed day: accounts in one currency of the pair that convert from the
# other, through an entry, a holding or their family's currency. The sync
# rebuilds balances converted at the old rate (Balance::SyncCache) and imports
# provider rates again for days a removed manual rate no longer covers.
class ManualExchangeRateRefreshJob < ApplicationJob
  queue_as :medium_priority

  def perform(from_currency, to_currency, start_date)
    start_date = start_date.to_date

    affected_accounts(from_currency, to_currency).find_each do |account|
      refresh(account, start_date)
    end
  end

  private
    def affected_accounts(from_currency, to_currency)
      Account.visible.joins(:family)
        .where(currency: [ from_currency, to_currency ])
        .where(<<~SQL.squish, pair: [ from_currency, to_currency ])
          (families.currency IN (:pair) AND families.currency <> accounts.currency)
          OR EXISTS (SELECT 1 FROM entries e WHERE e.account_id = accounts.id
                     AND e.currency IN (:pair) AND e.currency <> accounts.currency)
          OR EXISTS (SELECT 1 FROM holdings h WHERE h.account_id = accounts.id
                     AND h.currency IN (:pair) AND h.currency <> accounts.currency)
        SQL
    end

    # A running sync cannot widen its window, so it is asked for a full resync
    # once it finishes, as ExchangeRate::BalanceRefresh does.
    def refresh(account, start_date)
      running = account.syncs.visible.where(status: "syncing").first
      flagged = running&.with_lock do
        running.syncing? && running.update!(full_resync_requested: true)
      end

      account.sync_later(window_start_date: start_date) unless flagged
    end
end
