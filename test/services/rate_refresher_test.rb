require "test_helper"

class RateRefresherTest < ActiveSupport::TestCase
  # Setup a fake client as a controlled substitute for RateApiClient
  # Specify a lambda to do something during the call (on_call), return a specific reply or raise an error.
  class FakeClient
    attr_reader :calls

    def initialize(reply = nil, error: nil, on_call: nil)
      @reply = reply
      @error = error
      @on_call = on_call
      @calls = []
    end

    def fetch_rates(combinations, timeout:)
      @calls << { combinations:, timeout: }
      @on_call&.call
      raise @error if @error

      @reply
    end
  end

  # Setup helper functions
  def create_rate_obj(rate, period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom")
    { "period" => period, "hotel" => hotel, "room" => room, "rate" => rate }
  end

  def generate_full_rate_list
    PricingOptions.all_combinations.map { |combination| create_rate_obj(10_000, **combination) }
  end

  def read_rate(period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom")
    RateStore.new.read(period:, hotel:, room:)
  end

  # Setup tests
  test "asks for all 36 combinations in one call and stores them all" do
    # Setup the client and service with the ready replies
    client = FakeClient.new(generate_full_rate_list)
    refresh_service = RateRefresher.new(client:)

    result = refresh_service.call(timeout: 15)

    # make sure we make only 1 call with all combinations
    assert_equal 1, client.calls.size
    assert_equal PricingOptions.all_combinations, client.calls.first[:combinations]
    # Make sure the timeout in settings we set gets passed into the API call service
    assert_equal 15, client.calls.first[:timeout]
    # Evaluate the successful results if API service returns valid response
    assert_equal :success, result.status
    assert_equal 36, result.stored_count
  end

  test "validity starts when the request is sent, not when the reply arrives" do
    sent_at = Time.current
    # mock a slow response from the external rate API (40s in the future)
    slow_client = FakeClient.new(generate_full_rate_list, on_call: -> { travel 40.seconds }) 

    # The fake client ignores the timeout. 120 is symbolic since it matches an attempt that could wait 40s.
    RateRefresher.new(client: slow_client).call(timeout: 120)

    # Since we can have a few ms difference, compare that the results are within 1 second
    assert_in_delta sent_at, read_rate.fetched_at, 1
  end

  # Test rate value validations
  test "accepts rates sent as numbers or strings" do
    expected_rate = 10000
    client_with_string_rate = FakeClient.new([ create_rate_obj("#{expected_rate}") ])

    RateRefresher.new(client: client_with_string_rate).call(timeout: 15)

    assert_equal expected_rate, read_rate.value
  end

  test "accepts only whole-number rates" do
    mock_reply = [ 12.5, true, "0x1A", "1_000", "12.0", 0, -5 ].each_with_index.map do |bad_rate, i|
      create_rate_obj(bad_rate, **PricingOptions.all_combinations[i])
    end

    client_with_bad_rate_formats = FakeClient.new(mock_reply)

    result = RateRefresher.new(client: client_with_bad_rate_formats).call(timeout: 15)

    assert_equal 0, result.stored_count
  end

  # Check the rate list validation
  test "skips invalid entries, stores the rest and reports :partial" do
    mock_reply = [
      create_rate_obj(74600),                       # a valid rate (with default params)
      create_rate_obj(nil, room: "BooleanTwin"),    # not a valid rate - null
      create_rate_obj("abc", room: "RestfulKing"),  # not a valid rate - not a number
      create_rate_obj(500, hotel: "UnknownHotel")   # invalid parameter - not on list of allowed params
    ]

    client_with_invalid_responses = FakeClient.new(mock_reply)
    result = RateRefresher.new(client: client_with_invalid_responses).call(timeout: 15)

    # Only a single rate object is valid from the mock above
    assert_equal :partial, result.status
    assert_equal 1, result.stored_count
    assert_equal 74600, read_rate.value
    assert_nil read_rate(room: "BooleanTwin")
  end

  test "keeps the first price when the rate API repeats a combination" do
    client_with_repeat_response = FakeClient.new([ create_rate_obj(100), create_rate_obj(200) ]) 
    
    result = RateRefresher.new(client: client_with_repeat_response).call(timeout: 15)

    # only a single rate should have been written
    assert_equal 1, result.stored_count
    assert_equal 100, read_rate.value
  end

  test "reports :failed and keeps existing rates when the model fails" do
    # Store a rate with the default params
    original_price = 5000
    store_rate(rate: original_price)

    error_message = "slow response"
    client_with_timeout = FakeClient.new(error: RateApiClient::Timeout.new(error_message))

    result = RateRefresher.new(client: client_with_timeout).call(timeout: 15)

    assert_equal :failed, result.status
    assert_equal error_message, result.error
    assert_equal original_price, read_rate.value
  end
  
  test "Result object raises Argument error with unknown status" do
    assert_raises(ArgumentError) { RateRefresher::Result.new(status: :sucess, stored_count: 0, error: nil) }
    
    retryable = RateRefresher::STATUSES.select { |status| RateRefresher::Result.new(status:, stored_count: 0, error: nil).retryable? }
    assert_equal %i[partial failed], retryable
  end

  test "Result accepts a known status and answers status questions" do
    result = RateRefresher::Result.new(status: :partial, stored_count: 3, error: nil)

    assert result.partial?
    assert_not result.success?
  end

  test "Result object correctly identifies retryable statuses" do
    retryable = RateRefresher::STATUSES.select { |status| RateRefresher::Result.new(status:, stored_count: 0, error: nil).retryable? }
    assert_equal %i[partial failed], retryable
  end

  test "reports :unauthorized when the token is rejected" do
    client_with_invalid_token = FakeClient.new(error: RateApiClient::Unauthorized.new("Pricing model rejected our token (401)"))

    result = RateRefresher.new(client: client_with_invalid_token).call(timeout: 15)

    assert_equal :unauthorized, result.status
  end

  test "reports :quota_exceeded on a 429" do
    client_with_used_up_token = FakeClient.new(error: RateApiClient::QuotaExceeded.new("Rate limit exceeded (1000/day)"))

    result = RateRefresher.new(client: client_with_used_up_token).call(timeout: 15)

    assert_equal :quota_exceeded, result.status
  end
end
