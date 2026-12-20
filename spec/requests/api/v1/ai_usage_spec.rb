# frozen_string_literal: true

require 'swagger_helper'

RSpec.describe 'API V1 AI Usage', type: :request do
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
      role: 'member'
    )
  end

  let(:api_key) do
    key = ApiKey.generate_secure_key
    ApiKey.create!(
      user: user,
      name: 'API Docs Key',
      key: key,
      display_key: key,
      scopes: %w[read],
      source: 'mobile'
    )
  end

  let(:'X-Api-Key') { api_key.plain_key }

  path '/api/v1/ai_usage' do
    get "Retrieve the family's AI usage" do
      description <<~DESC.squish
        Any family member, with the read scope. Today's free allowance on the instance's AI key (days start
        at midnight in the family's timezone) and, when the family has its own AI key, that key's tokens
        today and over the last 30 days, by operation, with the estimated cost where it is known.
      DESC
      tags 'AI Usage'
      security [ { apiKeyAuth: [] } ]
      produces 'application/json'

      response '200', 'AI usage retrieved' do
        schema '$ref' => '#/components/schemas/AiUsage'

        before do
          allow_any_instance_of(Ai::Transport::Compatible).to receive(:probe).and_return('OK')
          family.create_ai_key!(provider: 'gemini', api_key: 'AIza-docs-1a2b', features: %w[chat])
        end

        run_test!
      end

      response '401', 'unauthorized' do
        schema '$ref' => '#/components/schemas/ErrorResponse'

        let(:'X-Api-Key') { nil }

        run_test!
      end
    end
  end
end
