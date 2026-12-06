# A rate a user entered for a currency pair, effective from its date until the
# next manual rate of the same pair (in either direction). Used for currencies
# whose real market rate no provider has, such as the Turkmen manat, where
# providers quote only the official rate.
#
# Manual rates are instance-wide, like every exchange rate: they convert
# amounts for every family on the installation.
#
# Every reader of exchange rates reads the exchange_rates table, several of
# them for an exact date or within ExchangeRate::Provided::NEAREST_RATE_LOOKBACK_DAYS.
# So a manual rate is written there as one row per day, in both directions,
# marked source "manual" (ManualExchangeRate::Pair). Provider imports stop the
# day before a pair's first manual rate and never write over manual rows.
class ManualExchangeRate < ApplicationRecord
  # Days are materialized one row per day, so a manual rate is not taken back
  # further than this.
  EARLIEST_DATE = Date.new(2000, 1, 1)
  MAX_FUTURE = 1.year

  normalizes :from_currency, :to_currency, with: ->(code) { code.to_s.strip.upcase }

  validates :from_currency, :to_currency, :date, :rate, presence: true
  validate :currencies_must_be_known_and_distinct
  validate :rate_must_convert_both_ways, if: -> { rate.present? }
  validate :date_must_be_in_range, if: -> { date.present? }
  validate :date_must_be_free_for_pair, if: -> { date.present? && from_currency.present? && to_currency.present? }

  before_save :lock_pairs_and_recheck_date
  before_destroy :lock_pairs
  after_save :rewrite_pairs
  after_destroy :rewrite_pairs
  after_commit :enqueue_follow_ups
  after_rollback :clear_follow_ups

  scope :for_pair, ->(a, b) { where(from_currency: a, to_currency: b).or(where(from_currency: b, to_currency: a)) }
  scope :chronological, -> { order(:date, :created_at) }

  class << self
    # The first date a manual rate governs the pair from, in either direction,
    # after carrying the latest manual rate forward to `through`. nil when the
    # pair has no manual rate.
    def carry_forward(from:, to:, through: Date.current)
      pair = ManualExchangeRate::Pair.new(from, to)
      first_date = pair.first_date
      return unless first_date

      pair.carry_forward!(through: through)
      first_date
    end

    # { id => the last day each of `rates` governs }, nil for the latest rate
    # of its pair. One query per pair.
    def effective_until(rates)
      next_dates = rates.map { |rate| [ rate.from_currency, rate.to_currency ].sort }.uniq.to_h do |a, b|
        [ [ a, b ], for_pair(a, b).order(:date).pluck(:date) ]
      end

      rates.to_h do |rate|
        next_date = next_dates.fetch([ rate.from_currency, rate.to_currency ].sort).find { |date| date > rate.date }
        [ rate.id, next_date&.prev_day ]
      end
    end

    # The manual rate that converts `from` into `to` on `date`, or nil when
    # no manual rate governs that date. Its stored row when that holds the
    # governing rate; an unsaved one while ManualExchangeRateMaterializeJob
    # has yet to write the day.
    def stored_rate(from:, to:, date:)
      governing = for_pair(from, to).where(date: ..date).order(:date).last
      return unless governing

      carry_forward(from: from, to: to, through: [ date, Date.current ].min)
      rate = governing.from_currency == from ? governing.rate : governing.inverse_rate
      stored = ExchangeRate.source_manual
        .where(from_currency: from, to_currency: to, date: governing.date..date)
        .order(date: :desc)
        .first
      return stored if stored&.rate == rate

      ExchangeRate.new(from_currency: from, to_currency: to, date: governing.date, rate: rate, source: "manual")
    end
  end

  # Inverses are stored to 12 decimal places, as provider inverses are.
  def inverse_rate
    (BigDecimal("1") / BigDecimal(rate.to_s)).round(12)
  end

  # The last day this rate governs, or nil while it is the pair's latest.
  def effective_until
    self.class.effective_until([ self ])[id]
  end

  private
    def currencies_must_be_known_and_distinct
      %i[from_currency to_currency].each do |attribute|
        code = public_send(attribute)
        errors.add(attribute, :inclusion) if code.present? && !Money::Currency.all.key?(code.downcase)
      end

      if from_currency.present? && from_currency == to_currency
        errors.add(:to_currency, :same_as_from_currency)
      end
    end

    def rate_must_convert_both_ways
      errors.add(:rate, :greater_than, count: 0) unless ExchangeRate.valid_rate?(rate) && ExchangeRate.valid_rate?(inverse_rate)
    end

    def date_must_be_in_range
      if date < EARLIEST_DATE
        errors.add(:date, :too_early, date: I18n.l(EARLIEST_DATE))
      elsif date > Date.current + MAX_FUTURE
        errors.add(:date, :too_late, date: I18n.l(Date.current + MAX_FUTURE))
      end
    end

    # One manual rate per pair and day, whichever direction it was entered in.
    def date_must_be_free_for_pair
      taken = self.class.for_pair(from_currency, to_currency).where(date: date).where.not(id: id).exists?
      errors.add(:date, :taken) if taken
    end

    # Concurrent saves of one pair, such as USD→TMT and TMT→USD on the same
    # day, wait for each other here, so the second sees the first.
    def lock_pairs_and_recheck_date
      pairs = [ [ from_currency, to_currency ] ]
      pairs << [ from_currency_in_database, to_currency_in_database ] if persisted?
      ManualExchangeRate::Pair.lock!(*pairs)
      date_must_be_free_for_pair
      throw :abort if errors.any?
    end

    def lock_pairs
      ManualExchangeRate::Pair.lock!([ from_currency_in_database, to_currency_in_database ])
    end

    # { [from, to] => the dates whose manual rate changed }, for the old pair
    # too when the currencies changed.
    def changed_dates_by_pair
      current = [ from_currency, to_currency ]
      return { current => [ date ] } if destroyed? || previously_new_record?

      previous = [ from_currency_before_last_save, to_currency_before_last_save ]
      if previous.sort == current.sort
        { current => [ date, date_before_last_save ].uniq }
      else
        { current => [ date ], previous => [ date_before_last_save ] }
      end
    end

    def rewrite_pairs
      @follow_ups ||= []
      changed_dates_by_pair.each do |(a, b), dates|
        deferred = ManualExchangeRate::Pair.new(a, b).rewrite!(changed: dates)
        @follow_ups << [ a, b, dates.min, deferred ]
      end
    end

    # Balances converted at the old rates are rebuilt from the earliest day
    # whose rate changed, once the pair's rows are written.
    def enqueue_follow_ups
      (@follow_ups || []).each do |a, b, refresh_from, deferred|
        if deferred
          ManualExchangeRateMaterializeJob.perform_later(a, b, deferred.first, deferred.last, refresh_from)
        else
          ManualExchangeRateRefreshJob.perform_later(a, b, refresh_from)
        end
      end
    ensure
      clear_follow_ups
    end

    def clear_follow_ups
      @follow_ups = nil
    end
end
