# frozen_string_literal: true

require 'swagger_helper'

RSpec.describe 'API V1 Exchange Rates', type: :request do
  let(:family) do
    Family.create!(
      name: 'API Family',
      currency: 'USD',
      locale: 'en',
      date_format: '%m-%d-%Y'
    )
  end

  let(:user) do
    family.users.create!(
      email: 'api-user@example.com',
      password: 'Password123!',
      password_confirmation: 'Password123!',
      role: 'super_admin'
    )
  end

  let(:api_key) do
    key = ApiKey.generate_secure_key
    ApiKey.create!(
      user: user,
      name: 'API Docs Key',
      key: key,
      display_key: key,
      scopes: %w[read_write],
      source: 'web'
    )
  end

  let(:'X-Api-Key') { api_key.plain_key }

  let!(:manual_exchange_rate) do
    ManualExchangeRate.create!(from_currency: 'USD', to_currency: 'TMT', date: 30.days.ago.to_date, rate: '19.8')
  end

  before do
    allow(Rails.application.config).to receive(:app_mode).and_return('self_hosted'.inquiry)
    allow_any_instance_of(ApplicationController).to receive(:redis_connected?).and_return(true)
  end

  path '/api/v1/exchange_rates' do
    get 'List manual exchange rates' do
      description <<~DESC.squish
        Manual exchange rates replace the exchange rate provider for their currency pair, in both
        directions, from their date until the next manual rate of the pair. Provider syncs never
        overwrite them. They apply to every family on the instance.
      DESC
      tags 'Exchange Rates'
      security [ { apiKeyAuth: [] } ]
      produces 'application/json'
      parameter name: :page, in: :query, type: :integer, required: false,
                description: 'Page number (default: 1)'
      parameter name: :per_page, in: :query, type: :integer, required: false, description: API_PER_PAGE_DESCRIPTION
      parameter name: :currency, in: :query, required: false,
                description: 'Only rates with this currency on either side',
                schema: { type: :string }
      parameter name: :start_date, in: :query, required: false,
                description: 'Only rates dated on or after this date',
                schema: { type: :string, format: :date }
      parameter name: :end_date, in: :query, required: false,
                description: 'Only rates dated on or before this date',
                schema: { type: :string, format: :date }

      response '200', 'manual exchange rates listed' do
        schema '$ref' => '#/components/schemas/ManualExchangeRateCollection'

        run_test!
      end

      response '401', 'unauthorized' do
        schema '$ref' => '#/components/schemas/ErrorResponse'

        let(:'X-Api-Key') { nil }

        run_test!
      end

      response '422', 'invalid filter' do
        schema '$ref' => '#/components/schemas/ErrorResponse'

        let(:start_date) { 'not-a-date' }

        run_test!
      end
    end

    post 'Create a manual exchange rate' do
      description <<~DESC.squish
        Self-hosted instances only; requires a user who manages the instance settings and the read_write scope. Stores the rate and
        rewrites the pair's daily rates from its date, then syncs the accounts it affects.
      DESC
      tags 'Exchange Rates'
      security [ { apiKeyAuth: [] } ]
      consumes 'application/json'
      produces 'application/json'
      parameter name: :body, in: :body, required: true, schema: { '$ref' => '#/components/schemas/ManualExchangeRateRequest' }

      let(:body) { { exchange_rate: { from_currency: 'USD', to_currency: 'TMT', date: Date.current.iso8601, rate: '20.5' } } }

      response '201', 'manual exchange rate created' do
        schema '$ref' => '#/components/schemas/ManualExchangeRate'

        run_test!
      end

      response '403', 'insufficient scope, not an instance settings manager, or a managed instance' do
        schema '$ref' => '#/components/schemas/ErrorResponse'

        before { allow(Rails.application.config).to receive(:app_mode).and_return('managed'.inquiry) }

        run_test!
      end

      response '422', 'invalid exchange rate' do
        schema '$ref' => '#/components/schemas/ErrorResponse'

        let(:body) { { exchange_rate: { from_currency: 'USD', to_currency: 'USD', date: Date.current.iso8601, rate: '0' } } }

        run_test!
      end
    end
  end

  path '/api/v1/exchange_rates/{id}' do
    parameter name: :id, in: :path, required: true, description: 'Manual exchange rate ID',
              schema: { type: :string, format: :uuid }

    let(:id) { manual_exchange_rate.id }

    get 'Retrieve a manual exchange rate' do
      tags 'Exchange Rates'
      security [ { apiKeyAuth: [] } ]
      produces 'application/json'

      response '200', 'manual exchange rate retrieved' do
        schema '$ref' => '#/components/schemas/ManualExchangeRate'

        run_test!
      end

      response '404', 'manual exchange rate not found' do
        schema '$ref' => '#/components/schemas/ErrorResponse'

        let(:id) { SecureRandom.uuid }

        run_test!
      end
    end

    patch 'Update a manual exchange rate' do
      description 'Self-hosted instances only; requires a user who manages the instance settings and the read_write scope.'
      tags 'Exchange Rates'
      security [ { apiKeyAuth: [] } ]
      consumes 'application/json'
      produces 'application/json'
      parameter name: :body, in: :body, required: true, schema: { '$ref' => '#/components/schemas/ManualExchangeRateRequest' }

      let(:body) { { exchange_rate: { rate: '21.2' } } }

      response '200', 'manual exchange rate updated' do
        schema '$ref' => '#/components/schemas/ManualExchangeRate'

        run_test!
      end

      response '404', 'manual exchange rate not found' do
        schema '$ref' => '#/components/schemas/ErrorResponse'

        let(:id) { SecureRandom.uuid }

        run_test!
      end

      response '422', 'invalid exchange rate' do
        schema '$ref' => '#/components/schemas/ErrorResponse'

        let(:body) { { exchange_rate: { date: '2026-02-30' } } }

        run_test!
      end
    end

    delete 'Delete a manual exchange rate' do
      description <<~DESC.squish
        Self-hosted instances only; requires a user who manages the instance settings and the read_write scope. The previous manual
        rate of the pair then covers its days; days before the pair's first manual rate go back to
        the provider at the next sync.
      DESC
      tags 'Exchange Rates'
      security [ { apiKeyAuth: [] } ]

      response '204', 'manual exchange rate deleted' do
        run_test!
      end

      response '404', 'manual exchange rate not found' do
        schema '$ref' => '#/components/schemas/ErrorResponse'

        let(:id) { SecureRandom.uuid }

        run_test!
      end
    end
  end
end
