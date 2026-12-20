# frozen_string_literal: true

require 'swagger_helper'

RSpec.describe 'API V1 Family AI Key', type: :request do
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
      role: 'admin'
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

  before do
    allow_any_instance_of(Ai::Transport::Compatible).to receive(:probe).and_return('OK')
  end

  path '/api/v1/family_ai_key' do
    get "Retrieve the family's AI key" do
      description <<~DESC.squish
        Family admins only. The features a family's own key serves (features) run on it, outside the
        platform's free AI quota. The key itself is never returned, only its last 4 characters.
      DESC
      tags 'Family AI Key'
      security [ { apiKeyAuth: [] } ]
      produces 'application/json'

      response '200', 'family AI key retrieved' do
        schema '$ref' => '#/components/schemas/FamilyAiKey'

        before { family.create_ai_key!(provider: 'gemini', api_key: 'AIza-docs-1a2b') }

        run_test!
      end

      response '404', 'the family has no AI key' do
        schema '$ref' => '#/components/schemas/ErrorResponse'

        run_test!
      end

      response '401', 'unauthorized' do
        schema '$ref' => '#/components/schemas/ErrorResponse'

        let(:'X-Api-Key') { nil }

        run_test!
      end
    end

    put "Add or replace the family's AI key" do
      description <<~DESC.squish
        Family admins only, with the read_write scope. The key is checked with a tiny request to the
        provider first; a key the provider refuses is not saved and the current key stays.
        Without api_key, a saved key changes only its features (and model). Returns 201 when the
        family had no key, 200 otherwise.
      DESC
      tags 'Family AI Key'
      security [ { apiKeyAuth: [] } ]
      consumes 'application/json'
      produces 'application/json'
      parameter name: :body, in: :body, required: true, schema: { '$ref' => '#/components/schemas/FamilyAiKeyRequest' }

      let(:body) { { family_ai_key: { provider: 'gemini', api_key: 'AIza-docs-1a2b', model: 'gemini-2.5-flash', features: %w[parse_capture chat] } } }

      response '201', 'family AI key added' do
        schema '$ref' => '#/components/schemas/FamilyAiKey'

        run_test!
      end

      response '200', 'family AI key replaced' do
        schema '$ref' => '#/components/schemas/FamilyAiKey'

        before { family.create_ai_key!(provider: 'openai', api_key: 'sk-docs-old') }

        run_test!
      end

      response '200', "the saved key's features changed" do
        schema '$ref' => '#/components/schemas/FamilyAiKey'

        let(:body) { { family_ai_key: { features: %w[chat categorize] } } }

        before { family.create_ai_key!(provider: 'openai', api_key: 'sk-docs-old') }

        run_test!
      end

      response '403', 'insufficient scope or not a family admin' do
        schema '$ref' => '#/components/schemas/ErrorResponse'

        before { user.update!(role: 'member') }

        run_test!
      end

      response '422', 'the provider refused the key, or the request is invalid' do
        schema '$ref' => '#/components/schemas/ErrorResponse'

        before do
          allow_any_instance_of(Ai::Transport::Compatible).to receive(:probe).and_raise(Ai::Error::Unauthorized.new('refused', status: 401))
        end

        run_test!
      end
    end

    delete "Remove the family's AI key" do
      description 'Family admins only, with the read_write scope. Captures go back to the platform AI and its free quota.'
      tags 'Family AI Key'
      security [ { apiKeyAuth: [] } ]

      response '204', 'family AI key removed' do
        before { family.create_ai_key!(provider: 'gemini', api_key: 'AIza-docs-1a2b') }

        run_test!
      end

      response '403', 'insufficient scope or not a family admin' do
        schema '$ref' => '#/components/schemas/ErrorResponse'

        before { user.update!(role: 'member') }

        run_test!
      end
    end
  end
end
