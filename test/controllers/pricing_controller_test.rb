require "test_helper"

class Api::V1::PricingControllerTest < ActionDispatch::IntegrationTest
  test "checks the API key before the parameters" do
    get api_v1_pricing_url
    assert_response :unauthorized
  end

  test "rejects requests without an API key" do
    get api_v1_pricing_url, params: { period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom" }

    assert_response :unauthorized
    assert_equal "Missing or invalid API key", JSON.parse(@response.body)["error"]
    assert_match(/Bearer/, @response.headers["WWW-Authenticate"])
  end

  test "rejects requests without a valid API key" do
    get api_v1_pricing_url, params: { period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom" },
                            headers: auth_headers("wrong-key")
    assert_response :unauthorized
  end

  test "accepts any of the configured keys, so keys can be rotated" do
    Rails.configuration.x.api_key_digests += [ Digest::SHA256.hexdigest("new-key") ]
    # ... a valid request with headers: auth_headers("new-key") is not a 401

    get api_v1_pricing_url, headers: auth_headers("new-key")

    assert_response :bad_request
    assert_equal "application/json", @response.media_type

    json_response = JSON.parse(@response.body)
    assert_includes json_response["error"], "Missing required parameters"
  end

  test "should get pricing with all parameters" do
    mock_body = {
      'rates' => [
        { 'period' => 'Summer', 'hotel' => 'FloatingPointResort', 'room' => 'SingletonRoom', 'rate' => '15000' }
      ]
    }.to_json

    mock_response = OpenStruct.new(success?: true, body: mock_body)

    RateApiClient.stub(:get_rate, mock_response) do
      get api_v1_pricing_url, params: { period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom" },
                              headers: auth_headers()

      assert_response :success
      assert_equal "application/json", @response.media_type

      json_response = JSON.parse(@response.body)
      assert_equal "15000", json_response["rate"]
    end
  end

  test "should return error when rate API fails" do
    mock_response = OpenStruct.new(success?: false, body: { 'error' => 'Rate not found' })

    RateApiClient.stub(:get_rate, mock_response) do
      get api_v1_pricing_url, params: { period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom" },
                              headers: auth_headers()

      assert_response :bad_request
      assert_equal "application/json", @response.media_type

      json_response = JSON.parse(@response.body)
      assert_includes json_response["error"], "Rate not found"
    end
  end

  test "should return error without any parameters" do
    get api_v1_pricing_url, headers: auth_headers()

    assert_response :bad_request
    assert_equal "application/json", @response.media_type

    json_response = JSON.parse(@response.body)
    assert_includes json_response["error"], "Missing required parameters"
  end

  test "should handle empty parameters" do
    get api_v1_pricing_url, params: { period: "", hotel: "", room: "" }, headers: auth_headers()

    assert_response :bad_request
    assert_equal "application/json", @response.media_type

    json_response = JSON.parse(@response.body)
    assert_includes json_response["error"], "Missing required parameters"
  end

  test "should reject invalid period" do
    get api_v1_pricing_url, params: { period: "summer-2024", hotel: "FloatingPointResort", room: "SingletonRoom" },
                            headers: auth_headers()

    assert_response :bad_request
    assert_equal "application/json", @response.media_type

    json_response = JSON.parse(@response.body)
    assert_includes json_response["error"], "Invalid period"
  end

  test "should reject invalid hotel" do
    get api_v1_pricing_url, params: { period: "Summer", hotel: "InvalidHotel", room: "SingletonRoom" },
                            headers: auth_headers()

    assert_response :bad_request
    assert_equal "application/json", @response.media_type

    json_response = JSON.parse(@response.body)
    assert_includes json_response["error"], "Invalid hotel"
  end

  test "should reject invalid room" do
    get api_v1_pricing_url, params: { period: "Summer", hotel: "FloatingPointResort", room: "InvalidRoom" },
                            headers: auth_headers()

    assert_response :bad_request
    assert_equal "application/json", @response.media_type

    json_response = JSON.parse(@response.body)
    assert_includes json_response["error"], "Invalid room"
  end
end
