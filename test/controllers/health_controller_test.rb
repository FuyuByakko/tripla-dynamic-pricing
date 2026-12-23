require "test_helper"

class HealthControllerTest < ActionDispatch::IntegrationTest
  test "is ok when every combination has a valid rate, and needs no API key" do
    RateStore.new.write_all(PricingOptions.all_combinations.map { |c| c.merge(rate: 100) }, fetched_at: 1.minute.ago)

    get health_url

    assert_response :success
    body = JSON.parse(@response.body)
    assert_equal "ok", body["status"]
    assert_equal 36, body["valid_rates_count"]
    assert_in_delta 60, body["oldest_rate_age_seconds"], 2
  end

  test "is degraded, but still 200, when rates are missing" do
    # store a single rate
    store_rate(rate: 100)

    get health_url

    assert_response :success
    body = JSON.parse(@response.body)
    assert_equal "degraded", body["status"]
    assert_equal 1, body["valid_rates_count"]
  end

  test "is 503 when no rates are available" do
    # store no rates into Redis rate
    get health_url

    assert_response :service_unavailable
    body = JSON.parse(@response.body)
    assert_equal "down", body["status"]
    assert_equal "No rates available", body["error"]
  end

  test "is 503 when Redis is down" do
    failing_store = Object.new
    def failing_store.read(**) = raise(Redis::CannotConnectError)

    RateStore.stub(:new, failing_store) { get health_url }

    assert_response :service_unavailable
    body = JSON.parse(@response.body)
    assert_equal "down", body["status"]
    assert_equal "Rate store unavailable", body["error"]
  end
end
