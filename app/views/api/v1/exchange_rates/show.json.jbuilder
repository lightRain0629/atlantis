# frozen_string_literal: true

json.partial! "exchange_rate", exchange_rate: @manual_exchange_rate, effective_until: @manual_exchange_rate.effective_until
