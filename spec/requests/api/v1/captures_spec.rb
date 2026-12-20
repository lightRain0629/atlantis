# frozen_string_literal: true

require 'swagger_helper'

RSpec.describe 'API V1 Captures', type: :request do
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
      scopes: %w[read_write],
      source: 'web'
    )
  end

  let(:'X-Api-Key') { api_key.plain_key }

  let(:cash) { family.accounts.create!(owner: user, name: 'Cash (USD)', balance: 100, currency: 'USD', accountable: Depository.create!) }
  let(:savings) { family.accounts.create!(owner: user, name: 'Savings', balance: 1000, currency: 'USD', accountable: Depository.create!) }

  let(:expense_operation) do
    { kind: 'expense', amount: '25.00', currency: 'USD', account_id: cash.id, name: 'Coffee', date: Date.current.iso8601 }
  end

  let(:draft) do
    user.captures.create!(family: family, input_text: 'coffee 25', source: 'app', operations: [ expense_operation.merge(index: 0) ])
  end

  let(:operation_schema) { { '$ref' => '#/components/schemas/CaptureOperation' } }

  quota_headers = lambda do |example_group|
    example_group.header 'X-Ai-Quota-Remaining', schema: { type: :integer }, required: false,
                         description: "Tokens left in the family's daily AI allowance; absent when the family isn't limited"
    example_group.header 'X-Ai-Quota-Reset', schema: { type: :string, format: :'date-time' }, required: false,
                         description: "When the allowance starts over (UTC); absent when the family isn't limited"
  end

  path '/api/v1/captures' do
    get 'List captures' do
      tags 'Captures'
      description "The authenticated user's captures, newest first."
      security [ { apiKeyAuth: [] } ]
      produces 'application/json'
      parameter name: :status, in: :query, required: false,
                schema: { type: :string, enum: %w[parsing failed draft needs_input auto_saved confirmed discarded] }
      parameter name: :page, in: :query, required: false, schema: { type: :integer, minimum: 1 }
      parameter name: :per_page, in: :query, required: false, schema: { type: :integer, minimum: 1, maximum: 100 }

      response '200', 'captures listed' do
        schema '$ref' => '#/components/schemas/CaptureCollection'
        quota_headers.call(self)

        before { draft }

        let(:status) { 'draft' }

        run_test!
      end

      response '422', 'unknown status' do
        schema '$ref' => '#/components/schemas/ErrorResponse'
        quota_headers.call(self)

        let(:status) { 'lost' }

        run_test!
      end

      response '401', 'unauthorized' do
        schema '$ref' => '#/components/schemas/ErrorResponse'

        let(:'X-Api-Key') { nil }

        run_test!
      end
    end

    post 'Create a capture' do
      tags 'Captures'
      description 'Parses text into operations. Returns a draft, a capture that needs input, one that was auto-saved, ' \
                  'or one whose parse failed (status failed, with error). A repeated client_ref is a retry: it returns the same ' \
                  'capture with 200 (parsing a failed one again), or 409 capture_in_progress with Retry-After while the first ' \
                  'request is still parsing. Operations the phone already parsed are sent with parser; the server then skips its ' \
                  'own parse and validates them, falling back to the server parse when none survive. Over the daily AI quota ' \
                  'a server parse fails with error.code quota_exceeded and error.resets_at.'
      security [ { apiKeyAuth: [] } ]
      consumes 'application/json'
      produces 'application/json'
      parameter name: :body, in: :body, required: true, schema: {
        type: :object,
        required: %w[text],
        properties: {
          text: { type: :string, example: 'coffee 25 manat' },
          source: { type: :string, enum: %w[app siri shortcut share api], default: 'api' },
          mode: { type: :string, enum: %w[auto draft], default: 'auto' },
          locale: { type: :string, example: 'ru' },
          client_ref: { type: :string, description: 'Idempotency key for this request' },
          operations: {
            type: :array,
            maxItems: Capture::MAX_OPERATIONS,
            items: { '$ref' => '#/components/schemas/CaptureOperation' },
            description: 'Operations parsed on the phone; requires parser'
          },
          parser: { type: :string, enum: Capture::DEVICE_PARSERS, description: 'Which on-device parser produced operations' }
        }
      }

      response '201', 'capture created' do
        schema '$ref' => '#/components/schemas/Capture'
        quota_headers.call(self)

        let(:body) { { text: 'coffee 25', source: 'app', client_ref: 'docs-1' } }

        run_test!
      end

      response '201', 'capture created from operations parsed on the phone' do
        schema '$ref' => '#/components/schemas/Capture'
        quota_headers.call(self)

        let(:body) { { text: 'coffee 25', mode: 'draft', parser: 'device:rules', operations: [ expense_operation.merge(confidence: 0.9) ] } }

        run_test!
      end

      response '200', 'existing capture returned for a repeated client_ref' do
        schema '$ref' => '#/components/schemas/Capture'
        quota_headers.call(self)

        before { user.captures.create!(family: family, input_text: 'coffee 25', client_ref: 'docs-1') }

        let(:body) { { text: 'coffee 25', client_ref: 'docs-1' } }

        run_test!
      end

      response '409', 'the first request with this client_ref is still parsing' do
        schema '$ref' => '#/components/schemas/ErrorResponse'
        quota_headers.call(self)
        header 'Retry-After', schema: { type: :integer }, description: 'Seconds to wait before retrying'

        before { user.captures.create!(family: family, input_text: 'coffee 25', client_ref: 'docs-2', status: 'parsing') }

        let(:body) { { text: 'coffee 25', client_ref: 'docs-2' } }

        run_test!
      end

      response '415', 'file uploads are not supported yet' do
        schema '$ref' => '#/components/schemas/ErrorResponse'
        quota_headers.call(self)

        let(:body) { { text: 'receipt', files: [ 'receipt.jpg' ] } }

        run_test!
      end

      response '422', 'validation error' do
        schema '$ref' => '#/components/schemas/ErrorResponse'
        quota_headers.call(self)

        let(:body) { { text: '' } }

        run_test!
      end
    end
  end

  path '/api/v1/captures/context' do
    get 'Get the parse context' do
      tags 'Captures'
      description "What the phone's own parser needs: today's date, the user's accounts, categories, people, the latest " \
                  'manual rates and the history index. Cache it with the ETag response header and send that header back ' \
                  'unchanged in If-None-Match (the version field itself is not the ETag).'
      security [ { apiKeyAuth: [] } ]
      produces 'application/json'
      parameter name: 'If-None-Match', in: :header, required: false, schema: { type: :string }

      response '200', 'parse context retrieved' do
        schema '$ref' => '#/components/schemas/CaptureParseContext'
        quota_headers.call(self)
        header 'ETag', schema: { type: :string }

        before { cash }

        run_test!
      end

      response '304', 'nothing changed since the ETag sent' do
        quota_headers.call(self)
        let(:'If-None-Match') do
          get '/api/v1/captures/context', headers: { 'X-Api-Key' => api_key.plain_key }
          response.headers['ETag']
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

  path '/api/v1/captures/{id}' do
    parameter name: :id, in: :path, required: true, schema: { type: :string, format: :uuid }

    get 'Show a capture' do
      tags 'Captures'
      security [ { apiKeyAuth: [] } ]
      produces 'application/json'

      response '200', 'capture retrieved' do
        schema '$ref' => '#/components/schemas/Capture'
        quota_headers.call(self)

        let(:id) { draft.id }

        run_test!
      end

      response '404', 'capture not found' do
        schema '$ref' => '#/components/schemas/ErrorResponse'
        quota_headers.call(self)

        let(:id) { SecureRandom.uuid }

        run_test!
      end
    end

    patch 'Replace the operations of a draft' do
      tags 'Captures'
      description 'Validates the operations as confirm would, without saving records. Only draft and needs_input captures can be changed.'
      security [ { apiKeyAuth: [] } ]
      consumes 'application/json'
      produces 'application/json'
      parameter name: :body, in: :body, required: true, schema: {
        type: :object,
        required: %w[operations],
        properties: { operations: { type: :array, items: { '$ref' => '#/components/schemas/CaptureOperation' } } }
      }

      let(:id) { draft.id }

      response '200', 'operations replaced' do
        schema '$ref' => '#/components/schemas/Capture'
        quota_headers.call(self)

        let(:body) { { operations: [ expense_operation.merge(amount: '30') ] } }

        run_test!
      end

      response '404', 'an account, category, merchant or tag the user cannot use' do
        schema '$ref' => '#/components/schemas/ErrorResponse'
        quota_headers.call(self)

        let(:body) { { operations: [ expense_operation.merge(account_id: SecureRandom.uuid) ] } }

        run_test!
      end

      response '409', 'capture is no longer editable' do
        schema '$ref' => '#/components/schemas/ErrorResponse'
        quota_headers.call(self)

        let(:id) { draft.tap { |c| c.update!(status: 'confirmed') }.id }
        let(:body) { { operations: [ expense_operation ] } }

        run_test!
      end

      response '422', 'invalid operations' do
        schema '$ref' => '#/components/schemas/CaptureValidationError'
        quota_headers.call(self)

        let(:body) { { operations: [ expense_operation.merge(amount: '-1') ] } }

        run_test!
      end
    end

    delete 'Discard a draft' do
      tags 'Captures'
      security [ { apiKeyAuth: [] } ]

      response '204', 'capture discarded' do
        quota_headers.call(self)
        let(:id) { draft.id }

        run_test!
      end
    end
  end

  path '/api/v1/captures/{id}/answer' do
    parameter name: :id, in: :path, required: true, schema: { type: :string, format: :uuid }

    post 'Answer questions and parse again' do
      tags 'Captures'
      description 'Adds the answers to the parser context and parses again. On a failed capture, an empty answers list ' \
                  'parses the input again (the retry for a capture created without client_ref). Over the daily AI quota the ' \
                  'capture fails with error.code quota_exceeded instead of parsing: its answers are kept, its questions and ' \
                  'operations cleared.'
      security [ { apiKeyAuth: [] } ]
      consumes 'application/json'
      produces 'application/json'
      parameter name: :body, in: :body, required: true, schema: {
        type: :object,
        required: %w[answers],
        properties: {
          answers: {
            type: :array,
            items: {
              type: :object,
              required: %w[question_id text],
              properties: { question_id: { type: :string }, text: { type: :string } }
            }
          }
        }
      }

      let(:id) do
        user.captures.create!(family: family, input_text: 'gave Arslan 50', status: 'needs_input',
                              questions: [ { id: 'q1', text: 'Lent or paid?', options: [ 'Lent to him', 'Paid for something' ], operation_index: 0 } ]).id
      end

      response '200', 'capture parsed again' do
        schema '$ref' => '#/components/schemas/Capture'
        quota_headers.call(self)

        let(:body) { { answers: [ { question_id: 'q1', text: 'Lent to him' } ] } }

        run_test!
      end

      response '502', 'the parser failed; the capture is unchanged' do
        schema '$ref' => '#/components/schemas/ErrorResponse'
        quota_headers.call(self)

        before { allow(Capture).to receive(:parser).and_return(->(_capture) { raise 'parser down' }) }

        let(:body) { { answers: [ { question_id: 'q1', text: 'Lent to him' } ] } }

        run_test!
      end

      response '422', 'unknown question' do
        schema '$ref' => '#/components/schemas/ErrorResponse'
        quota_headers.call(self)

        let(:body) { { answers: [ { question_id: 'q9', text: 'x' } ] } }

        run_test!
      end
    end
  end

  path '/api/v1/captures/{id}/confirm' do
    parameter name: :id, in: :path, required: true, schema: { type: :string, format: :uuid }

    post 'Confirm a capture' do
      tags 'Captures'
      description 'Creates every operation\'s records in one database transaction. Confirming again returns the same capture and entry_ids. ' \
                  'Optional operations replace the current ones first, as PATCH does.'
      security [ { apiKeyAuth: [] } ]
      consumes 'application/json'
      produces 'application/json'
      parameter name: :body, in: :body, required: false, schema: {
        type: :object,
        properties: { operations: { type: :array, items: { '$ref' => '#/components/schemas/CaptureOperation' } } }
      }

      let(:id) { draft.id }

      response '200', 'capture confirmed' do
        schema '$ref' => '#/components/schemas/Capture'
        quota_headers.call(self)

        let(:body) do
          { operations: [ expense_operation, { kind: 'transfer', amount: '50.00', currency: 'USD', account_id: cash.id, to_account_id: savings.id, date: Date.current.iso8601 } ] }
        end

        run_test!
      end

      response '409', 'capture has unanswered questions' do
        schema '$ref' => '#/components/schemas/ErrorResponse'
        quota_headers.call(self)

        let(:id) { draft.tap { |c| c.update!(status: 'needs_input', questions: [ { id: 'q1', text: '?' } ]) }.id }
        let(:body) { {} }

        run_test!
      end

      response '422', 'invalid operations (e.g. a transfer between currencies), an operation a record refuses, or a kind that cannot be saved yet' do
        schema '$ref' => '#/components/schemas/CaptureValidationError'
        quota_headers.call(self)

        let(:tmt) { family.accounts.create!(owner: user, name: 'Cash (TMT)', balance: 0, currency: 'TMT', accountable: Depository.create!) }
        let(:body) { { operations: [ { kind: 'transfer', amount: '50.00', currency: 'USD', account_id: cash.id, to_account_id: tmt.id } ] } }

        run_test!
      end
    end
  end

  path '/api/v1/captures/{id}/undo' do
    parameter name: :id, in: :path, required: true, schema: { type: :string, format: :uuid }

    post 'Undo a saved capture' do
      tags 'Captures'
      description 'Deletes the entries a confirm or auto-save created (transfers included) within 7 days of the capture.'
      security [ { apiKeyAuth: [] } ]
      produces 'application/json'

      response '200', 'capture undone' do
        schema '$ref' => '#/components/schemas/Capture'
        quota_headers.call(self)

        let(:id) { draft.confirm!.id }

        run_test!
      end

      response '409', 'undo window expired' do
        schema '$ref' => '#/components/schemas/ErrorResponse'
        quota_headers.call(self)

        let(:id) { draft.confirm!.tap { |c| c.update_columns(created_at: 8.days.ago) }.id }

        run_test!
      end
    end
  end
end
