# Writes a currency pair's manual rates into exchange_rates: one row per day,
# in both directions, from the pair's first manual rate through today (or its
# last manual rate, if that is later). Each day takes the latest manual rate on
# or before it, so a rate holds until the next one, however far apart they are.
#
# From the first manual date on, the pair is manual only: provider rows there
# are removed, and ExchangeRate.import_provider_rates stops the day before.
# Days after today are carried forward as they come, by #carry_forward!, which
# imports and lookups of the pair call.
#
# Writes of more than INLINE_DAYS days are left to
# ManualExchangeRateMaterializeJob, so a save or a lookup never writes decades
# of rows. Until it runs, ManualExchangeRate.stored_rate answers from the
# manual rates themselves.
class ManualExchangeRate::Pair
  BATCH_SIZE = 1000
  INLINE_DAYS = 400

  # Serializes writers of the given pairs (manual rate saves, the
  # materialize job, carry-forward) until the current transaction ends. Pairs
  # are locked in one order, so two writers can't wait on each other.
  def self.lock!(*pairs)
    pairs.map(&:sort).uniq.sort.each do |a, b|
      key = "manual_exchange_rates:#{a}:#{b}"
      ExchangeRate.connection.execute(ActiveRecord::Base.sanitize_sql_array([ "SELECT pg_advisory_xact_lock(hashtext(?))", key ]))
    end
  end

  def initialize(currency_a, currency_b)
    @currencies = [ currency_a, currency_b ]
  end

  def first_date
    manual_rates.minimum(:date)
  end

  # Rewrites the days a change to the manual rates on `changed` dates affects:
  # from the earliest of them to the day before the next manual rate, or the
  # end. Removes provider rows from the first manual date on and manual rows
  # outside the manual range. Returns the range it left for the job when it
  # is longer than `inline_limit`, else nil. Call inside a transaction that
  # holds .lock! for the pair.
  def rewrite!(changed:, inline_limit: INLINE_DAYS)
    rates = manual_rates.chronological.to_a

    if rates.empty?
      bump_cache_versions if stored_manual_rows.delete_all.positive?
      return
    end

    first = rates.first.date
    horizon = horizon_for(rates)
    removed = stored_rows.source_provider.where(date: first..).delete_all
    removed += stored_manual_rows.where.not(date: first..horizon).delete_all
    bump_cache_versions if removed.positive?

    next_rate = rates.find { |rate| rate.date > changed.max }
    start = [ changed.min, first ].max
    stop = next_rate ? next_rate.date.prev_day : horizon
    write(rates, start..stop, inline_limit: inline_limit)
  end

  # Writes `dates`, limited to the pair's manual range, whatever its length.
  def write_span!(dates)
    ExchangeRate.transaction do
      self.class.lock!(currencies)
      rates = manual_rates.chronological.to_a
      next if rates.empty?

      write(rates, [ dates.first, rates.first.date ].max..[ dates.last, horizon_for(rates) ].min)
    end
  end

  # Extends the pair's rows to `through` (or its last manual rate) when they
  # stop earlier. A gap longer than INLINE_DAYS goes to the job.
  def carry_forward!(through: Date.current)
    return unless missing_days(through)

    deferred = ExchangeRate.transaction do
      self.class.lock!(currencies)
      rates = manual_rates.chronological.to_a
      dates = missing_days(through, rates)
      write(rates, dates, inline_limit: INLINE_DAYS) if dates
    end

    ManualExchangeRateMaterializeJob.enqueue_once(*currencies, deferred) if deferred
  end

  private
    attr_reader :currencies

    def manual_rates
      ManualExchangeRate.for_pair(*currencies)
    end

    def stored_rows
      ExchangeRate.where(from_currency: currencies, to_currency: currencies).where("from_currency <> to_currency")
    end

    def stored_manual_rows
      stored_rows.source_manual
    end

    def horizon_for(rates)
      [ Date.current, rates.last.date ].max
    end

    # The days after the last stored manual row through `through` (or the last
    # manual rate), or nil when none are missing.
    def missing_days(through, rates = manual_rates.chronological.to_a)
      return if rates.empty?

      last_stored = stored_manual_rows.maximum(:date)
      start = last_stored ? [ last_stored.next_day, rates.first.date ].max : rates.first.date
      stop = [ through, rates.last.date ].max
      start..stop if start <= stop
    end

    # Upserts the rows for `dates`, or returns `dates` without writing them
    # when there are more than `inline_limit`.
    def write(rates, dates, inline_limit: nil)
      return if dates.first > dates.last
      return dates if inline_limit && (dates.last - dates.first).to_i + 1 > inline_limit

      upsert(rows_for(rates, dates))
      nil
    end

    # Rows for every day of `dates`, each at the latest of `rates` on or
    # before it. `rates` are chronological and the first is on or before the
    # first day.
    def rows_for(rates, dates)
      index = 0
      dates.flat_map do |day|
        index += 1 while rates[index + 1] && rates[index + 1].date <= day
        rate = rates[index]

        [
          { from_currency: rate.from_currency, to_currency: rate.to_currency, date: day, rate: rate.rate, source: "manual" },
          { from_currency: rate.to_currency, to_currency: rate.from_currency, date: day, rate: rate.inverse_rate, source: "manual" }
        ]
      end
    end

    # Rows that already exist keep their id; updated_at moves only when the
    # rate or source changes, which is what figure caches key on
    # (ExchangeRate.updated_at_version).
    def upsert(rows)
      rows.each_slice(BATCH_SIZE) do |batch|
        ExchangeRate.upsert_all(batch, unique_by: %i[from_currency to_currency date], update_only: %i[rate source])
      end
    end

    # Deleting rows does not move ExchangeRate.updated_at_version, so figures
    # cached with the removed rates would outlive them. Touching the newest
    # remaining row into each currency moves it.
    def bump_cache_versions
      currencies.each do |currency|
        ExchangeRate.where(to_currency: currency).order(updated_at: :desc).limit(1).touch_all
      end
    end
end
