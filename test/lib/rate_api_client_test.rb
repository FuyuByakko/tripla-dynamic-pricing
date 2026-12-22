require "test_helper"

class RateApiClientTest < ActiveSupport::TestCase
  COMBINATIONS = [
    { period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom" },
    { period: "Winter", hotel: "RecursionRetreat", room: "BooleanTwin" }
  ].freeze
  PRICING_URL = "http://rate-api.test/pricing".freeze

  def setup_req_res_stub(status: 200, body: "")
    stub_request(:post, PRICING_URL).to_return(status:, body:, headers: { "Content-Type" => "application/json" })
  end

  # Setup tests for successfull calls
  test "sends all combinations in one call with the token, and returns the rates" do
    rates_list = [
      { "period" => "Summer", "hotel" => "FloatingPointResort", "room" => "SingletonRoom", "rate" => 25000 },
      { "period" => "Winter", "hotel" => "RecursionRetreat", "room" => "BooleanTwin", "rate" => 72300 }
    ]
    setup_req_res_stub(body: { rates: rates_list }.to_json)

    assert_equal rates_list, RateApiClient.fetch_rates(COMBINATIONS, timeout: 15)
    assert_requested :post, PRICING_URL,
      headers: { "token" => "test-token", "Content-Type" => "application/json" },
      body: { attributes: COMBINATIONS }.to_json
  end

  # Setup tests for Auth, token quota replies
  test "raises Unauthorized when the model rejects our token" do
    [ 401, 403 ].each do |status|
      setup_req_res_stub(status:, body: { error: "Unauthorized" }.to_json)
      
      error = assert_raises(RateApiClient::Unauthorized) { RateApiClient.fetch_rates(COMBINATIONS, timeout: 15) }
      assert_equal "External pricing API token rejected - Unauthorized (#{status})", error.message
    end
  end

  test "raises QuotaExceeded on 429" do
    setup_req_res_stub(status: 429, body: { error: "Rate limit exceeded (1000/day)" }.to_json)

    error = assert_raises(RateApiClient::QuotaExceeded) { RateApiClient.fetch_rates(COMBINATIONS, timeout: 15) }
    assert_equal "Rate limit exceeded (1000/day)", error.message
  end

  # Setup tests for other error codes
  test "keeps the external APIs message for both error shapes" do
    setup_req_res_stub(status: 500, body: { message: "Failed to process rates due to an intermittent issue.", status: "error" }.to_json)
    error = assert_raises(RateApiClient::Error) { RateApiClient.fetch_rates(COMBINATIONS, timeout: 15) }
    assert_includes error.message, "intermittent issue"

    setup_req_res_stub(status: 500, body: { error: "An unexpected internal error occurred" }.to_json)
    error = assert_raises(RateApiClient::Error) { RateApiClient.fetch_rates(COMBINATIONS, timeout: 15) }
    assert_includes error.message, "unexpected internal error"
  end

  # Setup tests for a success response code, but without a parseable response
  # (JSON parse error, or no rates array)
  test "raises InvalidResponse for a 200 without a rates list" do
    [ "", "not json", "{}", { rates: nil }.to_json, [].to_json ].each do |body|
      setup_req_res_stub(body:)
      assert_raises(RateApiClient::InvalidResponse, "body: #{body.inspect}") do
        RateApiClient.fetch_rates(COMBINATIONS, timeout: 15)
      end
    end
  end

  test "treats an error reported with a 200 as a failure, and keeps its message" do
    setup_req_res_stub(body: { message: "Failed to process rates due to an intermittent issue.", status: "error" }.to_json)

    error = assert_raises(RateApiClient::InvalidResponse) { RateApiClient.fetch_rates(COMBINATIONS, timeout: 15) }
    assert_includes error.message, "intermittent issue"
  end

  # Setup tests for timeouts
  test "raises Timeout when the model is too slow" do
    stub_request(:post, PRICING_URL).to_raise(Net::ReadTimeout)

    assert_raises(RateApiClient::Timeout) { RateApiClient.fetch_rates(COMBINATIONS, timeout: 15) }
  end

  test "raises Timeout when sending the request stalls" do
    stub_request(:post, PRICING_URL).to_raise(Net::WriteTimeout)

    assert_raises(RateApiClient::Timeout) { RateApiClient.fetch_rates(COMBINATIONS, timeout: 15) }
  end

  test "stops a call that runs past its deadline, even if data keeps trickling in" do
    stub_request(:post, PRICING_URL).to_return { sleep 3; { status: 200, body: { rates: [] }.to_json } }

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_raises(RateApiClient::Timeout) { RateApiClient.fetch_rates(COMBINATIONS, timeout: 0.1) }

    # Deadline is OPEN_TIMEOUT_SECONDS + timeout = 2.1s
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2.5
  end

  test "raises Error when the model cannot be reached" do
    stub_request(:post, PRICING_URL).to_raise(Errno::ECONNREFUSED)

    assert_raises(RateApiClient::Error) { RateApiClient.fetch_rates(COMBINATIONS, timeout: 15) }
  end
end
