require "test_helper"

class Api::V1::PricingControllerTest < ActionDispatch::IntegrationTest
  # Setup helper functions
  VALID_PARAMS = { period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom" }.freeze

  def get_pricing(params = VALID_PARAMS, headers: auth_headers)
    get api_v1_pricing_url, params:, headers:
  end

  # Collects the JSON lines written by StructuredLog during the block.
  def capture_structured_logs
    output = StringIO.new
    original_logger = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(output)
    yield
    output.string.lines.filter_map { |line| JSON.parse(line) rescue nil }
  ensure
    Rails.logger = original_logger
  end

  def json_response
    JSON.parse(@response.body)
  end

  # validate API key behaviour

  test "checks the API key before the parameters" do
    get_pricing({}, headers: {})

    assert_response :unauthorized
  end

  test "rejects requests without an API key" do
    get_pricing(headers: {})

    assert_response :unauthorized
    assert_equal "Missing or invalid API key", JSON.parse(@response.body)["error"]
    assert_match(/Bearer/, @response.headers["WWW-Authenticate"])
  end
  
  test "rejects requests without a valid API key" do
    get_pricing(headers: auth_headers("wrong-key"))

    assert_response :unauthorized
    assert_equal "Missing or invalid API key", json_response["error"]
    assert_match(/Bearer/, @response.headers["WWW-Authenticate"])
  end

  test "accepts any of the configured keys, so keys can be rotated" do
    Rails.configuration.x.api_key_digests += [ Digest::SHA256.hexdigest("new-key") ]
    # ... a valid request with headers: auth_headers("new-key") is not a 401
    store_rate(rate: 74600)

    get_pricing({}, headers: auth_headers("new-key"))

    # API token check passes successfully and we fail at the rate getting
    assert_response :bad_request
    assert_equal "application/json", @response.media_type

    json_response = JSON.parse(@response.body)
    assert_includes json_response["error"], "Missing required parameters"
  end

  # Normal behaviour
  test "returns the stored rate with all parameters, without calling the model" do
    store_rate(rate: 15500)

    get_pricing

    assert_response :success
    assert_equal "application/json", @response.media_type
    assert_equal 15500, json_response["rate"]
    assert_not_requested :any, /rate-api/
  end

  test "logs each lookup with its parameters, request id and remaining validity" do
    store_rate(rate: 15500, fetched_at: 1.minute.ago)

    logs = capture_structured_logs do
      get_pricing(headers: auth_headers.merge("X-Request-Id" => "req-123"))
    end

    lookup = logs.find { |line| line["event"] == "pricing.lookup" }
    assert_equal "req-123", lookup["request_id"]
    assert_equal "cache_hit", lookup["outcome"]
    assert_equal [ "Summer", "FloatingPointResort", "SingletonRoom" ], lookup.values_at("period", "hotel", "room")
    assert_in_delta 60, lookup["rate_age_seconds"], 2
    assert_in_delta 240, lookup["valid_for_seconds"], 2
  end

  # test behaviour when rate or Redis is not available
  test "returns 503 with Retry-After when there is no valid rate" do
    # We do not store a rate beforehand
    get_pricing

    assert_response :service_unavailable
    assert_equal Api::V1::PricingController::RETRY_AFTER_SECONDS.to_s, @response.headers["Retry-After"]
    assert_includes json_response["error"], "No current rate is available"
  end

  test "returns 503 and does not call the model when Redis is down" do
    failing_store_mock = Object.new
    def failing_store_mock.read(**) = raise(Redis::CannotConnectError)

    RateStore.stub(:new, failing_store_mock) { get_pricing }

    assert_response :service_unavailable
    assert_includes json_response["error"], "No current rate is available"
    assert_not_requested :any, /rate-api/
  end

  # test handling the different parameters
  test "should return error without any parameters" do
    get_pricing({})

    assert_response :bad_request
    assert_equal "application/json", @response.media_type
    assert_includes json_response["error"], "Missing required parameters"
  end

  test "should handle empty parameters" do
    get_pricing({ period: "", hotel: "", room: "" })

    assert_response :bad_request
    assert_equal "application/json", @response.media_type
    assert_includes json_response["error"], "Missing required parameters"
  end

  test "should reject invalid period" do
    get_pricing(VALID_PARAMS.merge(period: "summer-2024"))

    assert_response :bad_request
    assert_equal "application/json", @response.media_type
    assert_includes json_response["error"], "Invalid period"
  end

  test "should reject invalid hotel" do
    get_pricing(VALID_PARAMS.merge(hotel: "InvalidHotel"))

    assert_response :bad_request
    assert_equal "application/json", @response.media_type
    assert_includes json_response["error"], "Invalid hotel"
  end

  test "should reject invalid room" do
    get_pricing(VALID_PARAMS.merge(room: "InvalidRoom"))

    assert_response :bad_request
    assert_equal "application/json", @response.media_type
    assert_includes json_response["error"], "Invalid room"
  end

  test "rejects a list where a single value is expected" do
    get_pricing(VALID_PARAMS.merge(period: [ "Summer" ]))

    assert_response :bad_request
  end
end
