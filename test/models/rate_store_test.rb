require "test_helper"

class RateStoreTest < ActiveSupport::TestCase
  setup { @store = RateStore.new }

  def redis = RedisConnection.client

  test "writes a single rate under its own key, with the request time" do
    sent_at = Time.current
    rates_list = [
      { period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom", rate: 100 },
    ]
    @store.write_all(rates_list, fetched_at: Time.current)

    payload = JSON.parse(redis.get("pricing:Summer:FloatingPointResort:SingletonRoom"))
    assert_equal 100, payload["value"]
    assert_equal sent_at.to_i, payload["fetched_at"]
  end

  test "writes several rates in one call, each readable on its own" do
    rates_list = [
      { period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom", rate: 100 },
      { period: "Winter", hotel: "GitawayHotel", room: "BooleanTwin", rate: 200 },
      { period: "Spring", hotel: "RecursionRetreat", room: "RestfulKing", rate: 300 }
    ]

    @store.write_all(rates_list, fetched_at: Time.current)

    assert_equal 3, redis.keys("pricing:*").size
    rates_list.each do |rate_obj|
      assert_equal rate_obj[:rate], @store.read(**rate_obj.slice(:period, :hotel, :room)).value
    end
  end

  test "a full batch is stored, each rate under its own combination" do
    # A different rate per combination, so a mix-up between keys would show immediately
    rates_list = PricingOptions.all_combinations.each_with_index.map { |combination, i| combination.merge(rate: 1000 + i) }

    @store.write_all(rates_list, fetched_at: Time.current)

    rates_list.each do |rate_obj|
      assert_equal rate_obj[:rate], @store.read(**rate_obj.slice(:period, :hotel, :room)).value
    end
  end

  test "a new write replaces the previous rate and updates the validity" do
    store_rate(rate: 100, fetched_at: 2.minutes.ago)
    updated_write_time = Time.current.change(usec: 0)
    store_rate(rate: 200, fetched_at: updated_write_time)

    stored = @store.read(period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom")
    expected_validity = updated_write_time + 5.minutes 
    assert_equal 200, stored.value
    assert_equal expected_validity, stored.expires_at
  end

  test "writing an empty list stores nothing and does not fail" do
    @store.write_all([], fetched_at: Time.current)

    assert_empty redis.keys("pricing:*")
  end

  test "returns a stored rate" do
    store_rate(rate: 74600)

    stored = @store.read(period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom")

    assert_equal 74600, stored.value
  end

  test "returns nil when nothing is stored" do
    assert_nil @store.read(period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom")
  end

  test "Redis sets the expiration time to 5 minutes from the request timing" do
    fetched_at = 40.seconds.ago # as if the model took 40 seconds to reply
    store_rate(rate: 12_000, fetched_at:)

    expires_at = RedisConnection.client.expiretime("pricing:Summer:FloatingPointResort:SingletonRoom")
    assert_equal fetched_at.to_i + 5.minutes.to_i, expires_at
  end

  # Even if Redis expiration fails, or we get a rate right on the verge of expiration (aka the key still exists in Redis),
  # our own expiry check prevents the invalid rate from being returned
  test "rechecks expiration of the record received from redis and does not return if not valid" do
    sent_at = Time.current.change(usec: 0) # travel_to drops sub-seconds, so start on a whole second
    store_rate(rate: 74600, fetched_at: sent_at)

    # travel_to moves Ruby's clock only, not Redis's so we get a "valid" record from Redis
    travel_to(sent_at + 4.minutes + 59.seconds) do
      assert @store.read(period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom")
    end
    travel_to(sent_at + 5.minutes) do
      assert_nil @store.read(period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom")
    end
  end
end
