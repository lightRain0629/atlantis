# Writes a long span of a pair's manual rows (ManualExchangeRate::Pair), which
# a save or a lookup leaves to the background, then resyncs the accounts that
# converted through those days.
class ManualExchangeRateMaterializeJob < ApplicationJob
  queue_as :medium_priority

  # Enqueues the job for a span once, however many lookups find it missing.
  def self.enqueue_once(currency_a, currency_b, dates)
    key = [ "manual_exchange_rate_materialize", *[ currency_a, currency_b ].sort, dates.first, dates.last ].join(":")
    return unless Rails.cache.write(key, true, unless_exist: true, expires_in: 1.hour)

    perform_later(currency_a, currency_b, dates.first, dates.last, dates.first)
  end

  def perform(currency_a, currency_b, start_date, end_date, refresh_from)
    ManualExchangeRate::Pair.new(currency_a, currency_b).write_span!(start_date.to_date..end_date.to_date)
    ManualExchangeRateRefreshJob.perform_later(currency_a, currency_b, refresh_from.to_date)
  end
end
