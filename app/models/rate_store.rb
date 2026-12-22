# Keeps the latest model rates in Redis, one key per period/hotel/room.
# An entry is valid for 5 minutes counted from when the request to the model was SENT
class RateStore
  VALIDITY = 5.minutes
  KEY_PREFIX = "pricing"

  # Create a small Data object to simplify access to the properties after read
  StoredRate = Data.define(:value, :fetched_at) do
    def expires_at = fetched_at + VALIDITY
    def age = Time.current - fetched_at
  end

  def initialize(redis: RedisConnection.client)
    @redis = redis
  end

  # Write obtained Rates to our cache.
  # Expiry is calculated based on the fetch time (model request timing).
  # Input:
  #   rates: [{ period:, hotel:, room:, rate: }, ...]
  #   fetched_at: # Tue, 22 Dec 2026 14:16:38.25 UTC (a Rails time object) - when the request to the model was sent
  def write_all(rates_list, fetched_at:)
    # Drop partial seconds and store in a standard time
    request_sent_at = fetched_at.to_i
    # The whole batch will have the same expiration time
    expires_at = request_sent_at + VALIDITY.to_i

    # use a pipelined write to set all 36 entries in 1 go 
    @redis.pipelined do |pipeline|
      rates_list.each do |rate_obj|
        rate_key = get_key(**rate_obj.slice(:period, :hotel, :room))
        payload = { value: rate_obj[:rate], fetched_at: request_sent_at }.to_json
        # EXAT drops the key at an absolute time, so Redis may expire a rate slightly early but never late.
        # https://redis.io/docs/latest/commands/set/
        pipeline.set(rate_key, payload, exat: expires_at)
      end
    end
  end

  # Returns a StoredRate, or nil when there is no valid rate.
  def read(period:, hotel:, room:)
    rate_key = get_key(period:, hotel:, room:)
    payload = @redis.get(rate_key)
    return unless payload

    rate_data = JSON.parse(payload)
    rate = StoredRate.new(value: rate_data["value"], fetched_at: Time.zone.at(rate_data["fetched_at"]))

    # Redis expires keys on its own clock.
    # Double check with internal time to guarantee an expired rate is never served
    rate if rate.expires_at > Time.current
  end

  private

  def get_key(period:, hotel:, room:)
    "#{KEY_PREFIX}:#{period}:#{hotel}:#{room}"
  end
end
