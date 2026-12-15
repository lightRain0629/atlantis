# frozen_string_literal: true

require "test_helper"
require Rails.root.join("test/support/capture_test_helper").to_s

class Api::V1::CapturesControllerTest < ActionDispatch::IntegrationTest
  include CaptureTestHelper

  setup do
    @user = users(:family_admin)
    @family = @user.family
    @account = accounts(:depository)
    @user.api_keys.active.destroy_all

    @read_key = ApiKey.create!(user: @user, name: "Read", scopes: [ "read" ], source: "web", display_key: "test_read_#{SecureRandom.hex(8)}")
    @write_key = ApiKey.create!(user: @user, name: "Write", scopes: [ "read_write" ], source: "mobile", display_key: "test_rw_#{SecureRandom.hex(8)}")
    @capture = captures(:draft)
  end

  # create

  test "create parses the text and returns a draft" do
    stub_capture_parser(operations: [ expense_operation ])

    assert_difference "Capture.count", 1 do
      post api_v1_captures_url, params: { text: "coffee 25", source: "app", mode: "draft", locale: "ru" }, headers: api_headers(@write_key), as: :json
    end

    assert_response :created
    body = response.parsed_body
    assert_equal "draft", body["status"]
    assert_equal "app", body["source"]
    assert_equal "coffee 25", body.dig("input", "text")
    assert_equal [], body.dig("input", "files")
    assert_equal "25.00", body.dig("operations", 0, "amount")
    assert_equal "Расход 25 USD · Checking Account. Сохранить?", body["speech"]
    assert_equal false, body["auto_saved"]
    assert_equal [], body["entry_ids"]
    assert_nil body["confirmed_at"]
  end

  test "create returns the existing capture for a repeated client_ref" do
    stub_capture_parser

    post api_v1_captures_url, params: { text: "coffee", client_ref: "ref-1" }, headers: api_headers(@write_key), as: :json
    assert_response :created
    first_id = response.parsed_body["id"]

    assert_no_difference "Capture.count" do
      post api_v1_captures_url, params: { text: "coffee", client_ref: "ref-1" }, headers: api_headers(@write_key), as: :json
    end
    assert_response :ok
    assert_equal first_id, response.parsed_body["id"]
  end

  test "a retry while the first request parses gets 409 with Retry-After" do
    create_capture(status: "parsing", client_ref: "siri-1")

    post api_v1_captures_url, params: { text: "coffee", client_ref: "siri-1" }, headers: api_headers(@write_key), as: :json

    assert_response :conflict
    assert_equal "capture_in_progress", response.parsed_body["error"]
    assert_equal "2", response.headers["Retry-After"]
  end

  test "a failed parse returns the capture with its error, and a retry parses it again" do
    Capture.stubs(:parser).returns(->(_capture) { raise "LLM timeout" })

    post api_v1_captures_url, params: { text: "coffee", client_ref: "siri-2" }, headers: api_headers(@write_key), as: :json

    assert_response :created
    body = response.parsed_body
    assert_equal "failed", body["status"]
    assert_equal({ "code" => "parse_failed", "message" => "The capture could not be parsed" }, body["error"])
    assert_not_includes response.body, "LLM timeout"

    stub_capture_parser(operations: [ expense_operation ])
    post api_v1_captures_url, params: { text: "coffee", client_ref: "siri-2" }, headers: api_headers(@write_key), as: :json

    assert_response :ok
    assert_equal body["id"], response.parsed_body["id"]
    assert_equal "draft", response.parsed_body["status"]
    assert_nil response.parsed_body["error"]
  end

  test "create validates its params" do
    [
      [ {}, "text is required" ],
      [ { text: { a: 1 } }, "text must be a string" ],
      [ { text: "x", source: "fax" }, "source must be one of app, siri, shortcut, share, api" ],
      [ { text: "x", mode: "maybe" }, "mode must be one of auto, draft" ],
      [ { text: "x", locale: "xx" }, "locale is not supported" ]
    ].each do |params, message|
      post api_v1_captures_url, params: params, headers: api_headers(@write_key), as: :json

      assert_response :unprocessable_entity
      assert_equal "validation_failed", response.parsed_body["error"]
      assert_equal message, response.parsed_body["message"]
    end
  end

  test "create refuses files until uploads are supported" do
    post api_v1_captures_url,
      params: { text: "receipt", files: [ fixture_file_upload("square-placeholder.png", "image/png") ] },
      headers: api_headers(@write_key)

    assert_response :unsupported_media_type
    assert_equal "unsupported_file_type", response.parsed_body["error"]
  end

  test "create needs a read_write key" do
    post api_v1_captures_url, params: { text: "coffee" }, headers: api_headers(@read_key), as: :json

    assert_response :forbidden
    assert_equal "insufficient_scope", response.parsed_body["error"]
  end

  test "requires authentication" do
    get api_v1_captures_url

    assert_response :unauthorized
  end

  # create with operations parsed on the phone

  test "create takes the phone's operations instead of parsing on the server" do
    server = stub_capture_parser

    post api_v1_captures_url,
      params: { text: "coffee 25", mode: "draft", parser: "device:rules", operations: [ expense_operation.merge("amount" => "25,5", "confidence" => 7) ] },
      headers: api_headers(@write_key), as: :json

    assert_response :created
    assert_empty server.calls
    body = response.parsed_body
    assert_equal "draft", body["status"]
    assert_equal "device:rules", body["parser"]
    assert_equal [ "25.50", @account.id, 1.0 ], body["operations"].first.values_at("amount", "account_id", "confidence")
  end

  test "the phone's operations are auto-saved under the same policy as the LLM's" do
    category = categories(:food_and_drink)
    [ 20, 25, 30 ].each_with_index do |amount, i|
      Entry.create!(account: @account, name: "Coffee", date: (i + 1).days.ago.to_date, currency: "USD", amount: amount, entryable: Transaction.new(category: category))
    end

    post api_v1_captures_url,
      params: { text: "coffee 25", parser: "device:apple_fm", operations: [ expense_operation(category_id: category.id, confidence: 0.9) ] },
      headers: api_headers(@write_key), as: :json

    assert_response :created
    assert_equal "auto_saved", response.parsed_body["status"]
    assert_equal true, response.parsed_body["auto_saved"]
    assert_equal "device:apple_fm", response.parsed_body["parser"]
  end

  test "create rejects another family's ids in the phone's operations and falls back to the server parse" do
    foreign_account = families(:empty).accounts.create!(name: "Theirs", accountable: Depository.new, balance: 0, currency: "EUR")
    server = stub_capture_parser(operations: [ expense_operation ], parser: "server:llm")

    post api_v1_captures_url,
      params: { text: "lunch 10", mode: "draft", parser: "device:local_model", operations: [
        expense_operation(account: foreign_account),
        transfer_operation(to: foreign_account)
      ] },
      headers: api_headers(@write_key), as: :json

    assert_response :created
    assert_equal 1, server.calls.size
    assert_equal "server:llm", response.parsed_body["parser"]
    assert_not_includes response.body, foreign_account.id
  end

  test "a cross-currency transfer becomes an exchange with an estimated received amount that confirm saves" do
    trust_wallet = @family.accounts.create_and_sync(
      { name: "Trust Wallet", balance: 0, currency: "USDT", accountable_type: "Depository", owner: @user }, skip_initial_sync: true
    )
    ExchangeRate.stubs(:find_or_fetch_rate).returns(ExchangeRate.new(from_currency: "USDT", to_currency: "USD", date: Date.current, rate: 0.99912))

    post api_v1_captures_url,
      params: { text: "15 usdt transfered from trust wallet to checking", parser: "device:rules",
                operations: [ transfer_operation(from: trust_wallet, to: @account, amount: "15", confidence: 0.95) ] },
      headers: api_headers(@write_key), as: :json

    assert_response :created
    body = response.parsed_body
    assert_equal "draft", body["status"], "an estimated exchange is never auto-saved"
    operation = body["operations"].sole
    assert_equal [ "exchange", "15.00", "USDT", "14.99" ], operation.values_at("kind", "amount", "currency", "to_amount")
    assert_equal "Exchange 15 USDT → 14.99 USD · Trust Wallet · → Checking Account", operation["summary"]
    assert_match "1 USDT = 0.99912 USD", operation["explanation"]

    assert_difference "Transfer.count", 1 do
      post confirm_api_v1_capture_url(body["id"]), headers: api_headers(@write_key), as: :json
    end

    assert_response :success
    outflow, inflow = Entry.find(response.parsed_body["entry_ids"])
    assert_equal [ trust_wallet, 15, "USDT" ], [ outflow.account, outflow.amount, outflow.currency ]
    assert_equal [ @account, -14.99, "USD" ], [ inflow.account, inflow.amount, inflow.currency ]
  end

  test "a cross-currency transfer with no rate asks how much arrived" do
    trust_wallet = @family.accounts.create_and_sync(
      { name: "Trust Wallet", balance: 0, currency: "USDT", accountable_type: "Depository", owner: @user }, skip_initial_sync: true
    )
    ExchangeRate.stubs(:find_or_fetch_rate).returns(nil)

    post api_v1_captures_url,
      params: { text: "15 usdt from trust wallet to checking", parser: "device:rules",
                operations: [ transfer_operation(from: trust_wallet, to: @account, amount: "15", confidence: 0.95) ] },
      headers: api_headers(@write_key), as: :json

    assert_response :created
    body = response.parsed_body
    assert_equal "needs_input", body["status"]
    assert_equal "exchange", body.dig("operations", 0, "kind")
    assert_equal [ { "id" => "q1", "text" => "How much arrived in Checking Account (USD)?", "options" => [], "operation_index" => 0 } ], body["questions"]
  end

  test "create validates the phone's operations and parser" do
    [
      [ { text: "x", operations: [ expense_operation ] }, "parser must be one of device:rules, device:apple_fm, device:local_model" ],
      [ { text: "x", operations: [ expense_operation ], parser: "server:llm" }, "parser must be one of device:rules, device:apple_fm, device:local_model" ],
      [ { text: "x", parser: "device:rules" }, "parser is only allowed with operations" ],
      [ { text: "x", operations: { kind: "expense" }, parser: "device:rules" }, "operations must be an array" ],
      [ { text: "x", operations: Array.new(21) { expense_operation }, parser: "device:rules" }, "operations can have at most 20 items" ]
    ].each do |params, message|
      assert_no_difference "Capture.count" do
        post api_v1_captures_url, params: params, headers: api_headers(@write_key), as: :json
      end

      assert_response :unprocessable_entity
      assert_equal message, response.parsed_body["message"]
    end
  end

  # context

  test "context returns the parse context with a version and history" do
    foreign_account = families(:empty).accounts.create!(name: "Theirs", accountable: Depository.new, balance: 0, currency: "USD")

    get context_api_v1_captures_url, headers: api_headers(@read_key)

    assert_response :success
    body = response.parsed_body
    assert_match(/\A\h{64}\z/, body["version"])
    assert_includes body["accounts"].map { |a| a["id"] }, @account.id
    assert_not_includes body["accounts"].map { |a| a["id"] }, foreign_account.id
    assert_equal %w[today timezone family_currency accounts categories counterparties rates history version].sort, body.keys.sort
    assert body["history"].all? { |row| row.keys.sort == %w[account_id amount category_id count currency kind last_used name] }
  end

  test "context answers 304 while nothing changed" do
    get context_api_v1_captures_url, headers: api_headers(@read_key)
    etag = response.headers["ETag"]
    assert etag.present?

    get context_api_v1_captures_url, headers: api_headers(@read_key).merge("If-None-Match" => etag)
    assert_response :not_modified
    assert_empty response.body

    @family.categories.create!(name: "Pets")
    get context_api_v1_captures_url, headers: api_headers(@read_key).merge("If-None-Match" => etag)
    assert_response :success
    assert_includes response.parsed_body["categories"].map { |c| c["name"] }, "Pets"
  end

  # capture-api.md tells clients to send the ETag header back, not `version`:
  # Rails digests the version into a weak ETag.
  test "context matches only the ETag header it sent, not the raw version" do
    get context_api_v1_captures_url, headers: api_headers(@read_key)
    version = response.parsed_body["version"]
    assert_not_equal version, response.headers["ETag"]

    get context_api_v1_captures_url, headers: api_headers(@read_key).merge("If-None-Match" => version)
    assert_response :success
  end

  test "context requires authentication" do
    get context_api_v1_captures_url

    assert_response :unauthorized
  end

  # index / show

  test "index lists the user's captures newest first" do
    older = create_capture(created_at: 2.days.ago)
    create_capture(user: users(:family_member))

    get api_v1_captures_url, headers: api_headers(@read_key)

    assert_response :success
    ids = response.parsed_body["captures"].map { |c| c["id"] }
    assert_equal [ @capture.id, older.id ], ids
    assert_equal({ "page" => 1, "per_page" => 25, "total_count" => 2, "total_pages" => 1 }, response.parsed_body["pagination"])
  end

  test "index filters by status and paginates" do
    confirmed = create_capture(status: "confirmed")

    get api_v1_captures_url, params: { status: "confirmed" }, headers: api_headers(@read_key)
    assert_equal [ confirmed.id ], response.parsed_body["captures"].map { |c| c["id"] }

    get api_v1_captures_url, params: { per_page: 1, page: 2 }, headers: api_headers(@read_key)
    assert_equal 1, response.parsed_body["captures"].size
    assert_equal 2, response.parsed_body.dig("pagination", "total_pages")

    get api_v1_captures_url, params: { status: "lost" }, headers: api_headers(@read_key)
    assert_response :unprocessable_entity
  end

  test "show returns a capture" do
    get api_v1_capture_url(@capture), headers: api_headers(@read_key)

    assert_response :success
    assert_equal @capture.id, response.parsed_body["id"]
    assert_equal "Coffee", response.parsed_body.dig("operations", 0, "name")
  end

  test "another family's or another member's capture is not found" do
    [ captures(:other_family_draft), create_capture(user: users(:family_member)) ].each do |capture|
      get api_v1_capture_url(capture), headers: api_headers(@read_key)
      assert_response :not_found
      assert_equal "not_found", response.parsed_body["error"]

      post confirm_api_v1_capture_url(capture), headers: api_headers(@write_key), as: :json
      assert_response :not_found
    end

    get api_v1_capture_url("not-a-uuid"), headers: api_headers(@read_key)
    assert_response :not_found
  end

  # update

  test "update replaces the operations" do
    patch api_v1_capture_url(@capture), params: { operations: [ expense_operation(amount: "12.5", category_id: categories(:food_and_drink).id) ] }, headers: api_headers(@write_key), as: :json

    assert_response :success
    operation = response.parsed_body["operations"].sole
    assert_equal "12.50", operation["amount"]
    assert_equal "Expense 12.5 USD · Food & Drink · Checking Account", operation["summary"]
    assert_equal({ "matched" => false, "similar_count" => 1, "pattern" => "Food & Drink · Checking Account · 10 USD" }, operation["recurring_match"])
  end

  test "update validates like confirm" do
    patch api_v1_capture_url(@capture), params: { operations: [ expense_operation(amount: "0") ] }, headers: api_headers(@write_key), as: :json

    assert_response :unprocessable_entity
    assert_equal "validation_failed", response.parsed_body["error"]
    assert_equal [ "operations[0].amount must be greater than 0" ], response.parsed_body["errors"]

    patch api_v1_capture_url(@capture), params: { operations: "nope" }, headers: api_headers(@write_key), as: :json
    assert_response :unprocessable_entity
  end

  test "update refuses values strong params would have dropped, oversized amounts and far dates" do
    [
      [ expense_operation(fee: "5"), "operations[0].fee must be an object" ],
      [ expense_operation(tag_ids: "abc"), "operations[0].tag_ids must be an array of ids" ],
      [ expense_operation(amount: "1e30"), "operations[0].amount must have at most 15 digits before the decimal point" ],
      [ expense_operation(amount: "0.00001"), "operations[0].amount must have at most 4 decimal places" ],
      [ expense_operation(date: 2.years.from_now.to_date.iso8601), /\Aoperations\[0\]\.date must be between / ]
    ].each do |operation, message|
      patch api_v1_capture_url(@capture), params: { operations: [ operation ] }, headers: api_headers(@write_key), as: :json

      assert_response :unprocessable_entity
      assert_equal "validation_failed", response.parsed_body["error"]
      assert_match message, response.parsed_body["errors"].sole
    end
  end

  test "update rejects another family's account as not found" do
    other = families(:empty).accounts.create!(name: "Other", accountable: Depository.new, balance: 0, currency: "USD")

    patch api_v1_capture_url(@capture), params: { operations: [ expense_operation(account: other) ] }, headers: api_headers(@write_key), as: :json

    assert_response :not_found
    assert_equal "not_found", response.parsed_body["error"]
    assert_equal "25.00", @capture.reload.operations.first["amount"]
  end

  test "update is refused once the capture is confirmed" do
    capture = create_capture(status: "confirmed")

    patch api_v1_capture_url(capture), params: { operations: [ expense_operation ] }, headers: api_headers(@write_key), as: :json

    assert_response :conflict
    assert_equal "capture_not_editable", response.parsed_body["error"]
  end

  test "update needs a read_write key" do
    patch api_v1_capture_url(@capture), params: { operations: [ expense_operation ] }, headers: api_headers(@read_key), as: :json

    assert_response :forbidden
  end

  # answer

  test "answer parses again with the answers" do
    capture = create_capture(status: "needs_input", questions: [ { "id" => "q1", "text" => "Which account?" } ])
    parser = stub_capture_parser(operations: [ expense_operation ])

    post answer_api_v1_capture_url(capture), params: { answers: [ { question_id: "q1", text: "Checking" } ] }, headers: api_headers(@write_key), as: :json

    assert_response :success
    assert_equal "draft", response.parsed_body["status"]
    assert_equal [ { "question_id" => "q1", "text" => "Checking" } ], parser.calls.sole.answers
  end

  test "a failing family AI key is reported as family_ai_key_failed" do
    Capture.stubs(:parser).returns(->(_capture) { raise Capture::FamilyAiKeyFailedError.new(reason: :unauthorized) })

    post api_v1_captures_url, params: { text: "coffee" }, headers: api_headers(@write_key), as: :json

    assert_response :created
    error = response.parsed_body["error"]
    assert_equal "family_ai_key_failed", error["code"]
    assert_match "Fix the key or remove it in Settings", error["message"]
  end

  test "answer returns 502 and keeps the capture when the parser fails" do
    capture = create_capture(status: "needs_input", questions: [ { "id" => "q1", "text" => "?" } ])
    Capture.stubs(:parser).returns(->(_capture) { raise "LLM timeout" })

    post answer_api_v1_capture_url(capture), params: { answers: [ { question_id: "q1", text: "x" } ] }, headers: api_headers(@write_key), as: :json

    assert_response :bad_gateway
    assert_equal "parse_failed", response.parsed_body["error"]
    assert capture.reload.needs_input?
    assert_empty capture.answers
  end

  test "answer with no answers parses a failed capture again" do
    capture = create_capture(status: "failed", parse_error: "The capture could not be parsed")
    stub_capture_parser(operations: [ expense_operation ])

    post answer_api_v1_capture_url(capture), params: { answers: [] }, headers: api_headers(@write_key), as: :json

    assert_response :ok
    assert_equal "draft", response.parsed_body["status"]
    assert_nil response.parsed_body["error"]
  end

  test "answer validates the answers" do
    capture = create_capture(status: "needs_input", questions: [ { "id" => "q1", "text" => "?" } ])

    post answer_api_v1_capture_url(capture), params: { answers: [ { question_id: "q2", text: "x" } ] }, headers: api_headers(@write_key), as: :json
    assert_response :unprocessable_entity

    post answer_api_v1_capture_url(capture), params: {}, headers: api_headers(@write_key), as: :json
    assert_response :unprocessable_entity
  end

  # confirm

  test "confirm saves the operations once" do
    assert_difference "Entry.count", 1 do
      post confirm_api_v1_capture_url(@capture), headers: api_headers(@write_key), as: :json
    end

    assert_response :success
    body = response.parsed_body
    assert_equal "confirmed", body["status"]
    assert_equal 1, body["entry_ids"].size
    assert body["confirmed_at"].present?

    assert_no_difference "Entry.count" do
      post confirm_api_v1_capture_url(@capture), headers: api_headers(@write_key), as: :json
    end
    assert_response :success
    assert_equal body["entry_ids"], response.parsed_body["entry_ids"]
  end

  test "confirm with operations edits then saves them" do
    assert_difference "Transfer.count", 1 do
      post confirm_api_v1_capture_url(@capture), params: { operations: [ expense_operation, transfer_operation ] }, headers: api_headers(@write_key), as: :json
    end

    assert_response :success
    assert_equal 3, response.parsed_body["entry_ids"].size
    assert_equal %w[expense transfer], response.parsed_body["operations"].map { |op| op["kind"] }
  end

  test "confirm saves nothing when one operation fails" do
    tmt = @family.accounts.create!(name: "Cash (TMT)", accountable: Depository.new, balance: 0, currency: "TMT")
    operations = [ expense_operation, transfer_operation(kind: "exchange", to: tmt, amount: "100000000000000", rate: "100000") ]

    assert_no_difference "Entry.count" do
      post confirm_api_v1_capture_url(@capture), params: { operations: operations }, headers: api_headers(@write_key), as: :json
    end

    assert_response :unprocessable_entity
    assert_equal "validation_failed", response.parsed_body["error"]
    assert_equal [ "operations[1].record is too large to save" ], response.parsed_body["errors"]
    assert_equal "draft", @capture.reload.status
  end

  test "confirm explains why a transfer between currencies can't be saved" do
    tmt = @family.accounts.create!(name: "Cash (TMT)", accountable: Depository.new, balance: 0, currency: "TMT")
    capture = create_capture(operations: [ transfer_operation(to: tmt) ])

    assert_no_difference "Entry.count" do
      post confirm_api_v1_capture_url(capture), headers: api_headers(@write_key), as: :json
    end

    assert_response :unprocessable_entity
    body = response.parsed_body
    assert_equal "validation_failed", body["error"]
    assert_equal "Checking Account (USD) and Cash (TMT) use different currencies. Say how much arrived, or record it as an exchange.", body["message"]
    assert_equal [ "operations[0].to_account_id has a different currency (TMT); use kind exchange" ], body["errors"]
    detail = body["details"].sole
    assert_equal [ 0, "to_account_id", "currency_mismatch", body["message"] ], detail.values_at("operation_index", "field", "code", "message")
    assert_equal({ "id" => @account.id, "name" => "Checking Account", "currency" => "USD" }, detail["account"])
    assert_equal({ "id" => tmt.id, "name" => "Cash (TMT)", "currency" => "TMT" }, detail["to_account"])
  end

  test "confirm refuses debt kinds while there is no DebtRecorder" do
    Capture::Recorder.stubs(:debt_recorder).returns(nil)

    post confirm_api_v1_capture_url(@capture), params: { operations: [ expense_operation(kind: "lend", counterparty: { name: "Batyr" }) ] }, headers: api_headers(@write_key), as: :json

    assert_response :unprocessable_entity
    assert_equal "unsupported_kind", response.parsed_body["error"]
  end

  test "confirm rejects another family's account" do
    other = families(:empty).accounts.create!(name: "Other", accountable: Depository.new, balance: 0, currency: "USD")

    assert_no_difference "Entry.count" do
      post confirm_api_v1_capture_url(@capture), params: { operations: [ transfer_operation(to: other) ] }, headers: api_headers(@write_key), as: :json
    end

    assert_response :not_found
  end

  test "confirm refuses an account the user can only read" do
    member = users(:family_member)
    key = ApiKey.create!(user: member, name: "Member", scopes: [ "read_write" ], source: "web", display_key: "test_member_#{SecureRandom.hex(8)}")
    capture = create_capture(user: member, operations: [ expense_operation(account: accounts(:credit_card)) ])

    post confirm_api_v1_capture_url(capture), headers: api_headers(key), as: :json

    assert_response :forbidden
    assert_equal "forbidden", response.parsed_body["error"]
  end

  test "confirm refuses a capture with open questions" do
    capture = create_capture(status: "needs_input", operations: [ expense_operation ], questions: [ { "id" => "q1", "text" => "?" } ])

    post confirm_api_v1_capture_url(capture), headers: api_headers(@write_key), as: :json

    assert_response :conflict
    assert_equal "capture_needs_input", response.parsed_body["error"]
  end

  test "confirm needs a read_write key" do
    post confirm_api_v1_capture_url(@capture), headers: api_headers(@read_key), as: :json

    assert_response :forbidden
  end

  # undo

  test "undo deletes the created entries" do
    @capture.confirm!

    assert_difference "Entry.count", -1 do
      post undo_api_v1_capture_url(@capture), headers: api_headers(@write_key), as: :json
    end

    assert_response :success
    assert_equal "discarded", response.parsed_body["status"]
    assert_equal [], response.parsed_body["entry_ids"]
  end

  test "undoing twice is a no-op the second time" do
    @capture.confirm!
    @capture.undo!

    assert_no_difference "Entry.count" do
      post undo_api_v1_capture_url(@capture), headers: api_headers(@write_key), as: :json
    end

    assert_response :success
    assert_equal "discarded", response.parsed_body["status"]
  end

  test "undo is refused after seven days" do
    @capture.confirm!
    @capture.update_columns(created_at: 8.days.ago)

    assert_no_difference "Entry.count" do
      post undo_api_v1_capture_url(@capture), headers: api_headers(@write_key), as: :json
    end

    assert_response :conflict
    assert_equal "undo_window_expired", response.parsed_body["error"]
  end

  test "undo is refused for a draft" do
    post undo_api_v1_capture_url(@capture), headers: api_headers(@write_key), as: :json

    assert_response :conflict
    assert_equal "capture_not_undoable", response.parsed_body["error"]
  end

  # destroy

  test "destroy discards a draft" do
    delete api_v1_capture_url(@capture), headers: api_headers(@write_key)

    assert_response :no_content
    assert @capture.reload.discarded?
  end

  test "destroy is refused for a confirmed capture" do
    capture = create_capture(status: "confirmed")

    delete api_v1_capture_url(capture), headers: api_headers(@write_key)

    assert_response :conflict
  end

  test "destroy needs a read_write key" do
    delete api_v1_capture_url(@capture), headers: api_headers(@read_key)

    assert_response :forbidden
  end

  private
    def api_headers(api_key)
      { "X-Api-Key" => api_key.display_key }
    end
end
