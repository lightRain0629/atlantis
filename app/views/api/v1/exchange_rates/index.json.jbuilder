# frozen_string_literal: true

effective_until = ManualExchangeRate.effective_until(@manual_exchange_rates)

json.exchange_rates @manual_exchange_rates do |exchange_rate|
  json.partial! "exchange_rate", exchange_rate: exchange_rate, effective_until: effective_until[exchange_rate.id]
end

json.pagination do
  json.page @pagy.page
  json.per_page @per_page
  json.total_count @pagy.count
  json.total_pages @pagy.pages
end
