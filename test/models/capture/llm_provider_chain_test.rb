require "test_helper"

class Capture::LlmProviderChainTest < ActiveSupport::TestCase
  PARAMS = { text: "coffee 25 manat", context: {}, conversation: [] }.freeze

  setup do
    @user = users(:family_admin)
    @family = @user.family
    @chain = Capture::LlmProviderChain.new(family: @family, user: @user)
    use_ai_routes(parse_capture: %w[openai/gpt-4.1-mini gpu/qwen3-8b])
  end

  test "tries the platform's routes in order and moves on when one is down" do
    openai = provider_returning(failed_with(:upstream))
    gpu = provider_returning(success)
    Provider::Openai.expects(:new).with("test-key", has_entries(uri_base: nil, model: "gpt-4.1-mini")).returns(openai)
    Provider::Openai.expects(:new).with("test-key", has_entries(uri_base: "http://gpu.local:8080/v1", model: "qwen3-8b")).returns(gpu)

    assert_difference -> { DebugLogEntry.where(level: "warn", source: "capture_parser").count }, 1 do
      assert @chain.parse_capture(**PARAMS, family: @family).success?
    end
    assert_equal 1, openai.calls.size
    assert_equal 1, gpu.calls.size
  end

  test "moves on after timeouts and unreachable routes, and returns the last failure when all fail" do
    Provider::Openai.stubs(:new).returns(provider_returning(failed_with(:timeout)), provider_returning(failed_with(:unreachable)))

    response = @chain.parse_capture(**PARAMS, family: @family)

    assert_not response.success?
    assert_equal :unreachable, response.error.failure_code
  end

  test "stops at a failure the next route would share, such as a refused request" do
    gpu = provider_returning(success)
    Provider::Openai.stubs(:new).returns(provider_returning(failed_with(:refused)), gpu)

    assert_equal :refused, @chain.parse_capture(**PARAMS, family: @family).error.failure_code
    assert_empty gpu.calls
  end

  test "builds each route's provider with that endpoint's headers and timeout" do
    endpoint = Ai::Config::Endpoint.new(name: "gateway", protocol: :compatible, base_url: "http://gateway.local/v1", api_key: "gw-key",
                                        extra_headers: { "X-Gateway-Token" => "route-token" }, timeout_seconds: 7)
    route = Ai::Route.new(feature: :parse_capture, model: Ai::Config::Model.new(endpoint: endpoint, name: "m1", capabilities: %i[structured_output]))
    Ai::Router.any_instance.stubs(:resolve).returns(Ai::Plan.new(feature: :parse_capture, lane: :interactive, routes: [ route ]))
    Provider::Openai.expects(:new).with("gw-key", uri_base: "http://gateway.local/v1", model: "m1",
                                        extra_headers: { "X-Gateway-Token" => "route-token" }, request_timeout: 7)
                    .returns(provider_returning(success))

    assert @chain.parse_capture(**PARAMS, family: @family).success?
  end

  test "raises when the platform has no route that can parse" do
    use_ai_routes(parse_capture: [])

    assert_raises(Capture::Error) { @chain.parse_capture(**PARAMS, family: @family) }
  end

  test "a family key is used alone, and its usage is marked as the family's" do
    own = provider_returning(success)
    FamilyAiKey.any_instance.stubs(:llm_provider).returns(own)
    create_family_key
    Provider::Openai.expects(:new).never

    assert chain.parse_capture(**PARAMS, family: @family).success?
    assert_equal 1, own.calls.size
  end

  test "a family key that doesn't serve capture parsing leaves it on the platform" do
    create_family_key.update!(features: %w[chat])
    gpu = provider_returning(success)
    Provider::Openai.stubs(:new).returns(gpu)
    FamilyAiKey.any_instance.expects(:llm_provider).never

    assert chain.parse_capture(**PARAMS, family: @family).success?
    assert_equal 1, gpu.calls.size
  end

  test "a failing family key fails the parse instead of falling back to the platform" do
    key_failure = Provider::Response.new(success?: false, data: nil, error: FamilyAiKey::FailedError.new(:unauthorized))
    FamilyAiKey.any_instance.stubs(:llm_provider).returns(provider_returning(key_failure))
    create_family_key
    Provider::Openai.expects(:new).never

    error = assert_raises(Capture::FamilyAiKeyFailedError) { chain.parse_capture(**PARAMS, family: @family) }
    assert_equal "family_ai_key_failed", error.code
    assert_match "(unauthorized)", error.message
    assert_match "remove it in Settings", error.message
  end

  test "an unusable answer on the family key is an ordinary parse failure" do
    FamilyAiKey.any_instance.stubs(:llm_provider).returns(provider_returning(failed_with(:invalid_output)))
    create_family_key
    Provider::Openai.expects(:new).never

    response = chain.parse_capture(**PARAMS, family: @family)

    assert_not response.success?
    assert_equal :invalid_output, response.error.failure_code
  end

  test "a family key makes parsing available without platform AI, but still needs the person's switch" do
    use_no_ai
    assert_not chain.available?

    create_family_key
    assert chain.available?

    @user.update!(ai_enabled: false)
    assert_not chain.available?
  end

  test "asks the router once per parse and passes on why parsing is unavailable" do
    Provider::Openai.stubs(:new).returns(provider_returning(success))
    Ai::Router.any_instance.expects(:resolve).with(:parse_capture).once.returns(Ai::Plan.new(feature: :parse_capture, lane: :interactive, routes: Ai::Config.current.routes_for(:parse_capture)))

    assert @chain.available?
    assert @chain.parse_capture(**PARAMS, family: @family).success?

    over_quota = Capture::LlmProviderChain.new(family: @family, user: @user)
    Ai::Router.any_instance.expects(:resolve).with(:parse_capture).once.returns(Ai::Availability.unavailable(:parse_capture, :quota_exceeded))

    assert_equal :quota_exceeded, over_quota.availability.reason
    assert_not over_quota.available?
  end

  test "family-key calls write usage rows marked key: family" do
    create_family_key
    OpenAI::Client.any_instance.stubs(:chat).returns(
      "choices" => [ { "message" => { "content" => { operations: [], questions: [] }.to_json } } ],
      "usage" => { "prompt_tokens" => 1500, "completion_tokens" => 200, "total_tokens" => 1700 }
    )

    assert_difference -> { @family.llm_usages.count }, 1 do
      assert chain.parse_capture(**PARAMS, family: @family).success?
    end
    usage = @family.llm_usages.order(:created_at).last
    assert_equal "family", usage.metadata["key"]
    assert_equal "parse_capture", usage.operation
    assert_equal 1700, usage.total_tokens
  end

  private
    FakeProvider = Struct.new(:response, :calls) do
      def parse_capture(**params)
        calls << params
        response
      end
    end

    def chain = Capture::LlmProviderChain.new(family: @family.reload, user: @user)

    def create_family_key
      Ai::Transport::Compatible.any_instance.stubs(:probe).returns("OK")
      @family.create_ai_key!(provider: "gemini", api_key: "AIza-family-key")
    end

    def provider_returning(response) = FakeProvider.new(response, [])

    def success = Provider::Response.new(success?: true, data: { "operations" => [] }, error: nil)

    def failed_with(code)
      Provider::Response.new(success?: false, data: nil, error: Provider::Openai::Error.new("failed", failure_code: code))
    end
end
