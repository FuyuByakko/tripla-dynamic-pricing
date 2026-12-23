module Api::V1
  class PricingService < BaseService
    UNAVAILABLE_MESSAGE = "No current rate is available right now. Please retry shortly.".freeze

    def initialize(period:, hotel:, room:, store: RateStore.new)
      @period = period
      @hotel = hotel
      @room = room
      @store = store
    end

    # Service only reads from the rate store, and the refresher keeps the store up to date.
    # User requests never call the model directly.
    # External Rate API usage stays independent of traffic and inside the daily quota. 
    def run
      stored_rate = @store.read(period: @period, hotel: @hotel, room: @room)

      if stored_rate
        @result = stored_rate.value
        log_event(
          outcome: "cache_hit",
          rate_age_seconds: stored_rate.age.round(1),
          # confirm that the 5 minute validity is never broken
          # validity close to 0 means refreshes might be slow and how the requests fall on the 5 minute validity window 
          valid_for_seconds: (stored_rate.expires_at - Time.current).round(1)
        )
      else
        errors << UNAVAILABLE_MESSAGE
        # A cache miss means the refresher is behind (service issue or API responses slow), so set as warning.
        log_event(outcome: "cache_miss", level: :warn)
      end
    rescue Redis::BaseError => e
      # Client should not see the internal error, so send same answer as for a miss.
      # The internal log says what really happened (logged as actual error).
      errors << UNAVAILABLE_MESSAGE
      log_event(outcome: "store_unavailable", error: e.class.name, level: :error)
    end

    private

    # Parameters are safe to log: checks have completed in the controller.
    # The request id is added by StructuredLog.
    def log_event(level: :info, **fields)
      StructuredLog.public_send(level, StructuredLog::Events::PRICING_LOOKUP, period: @period, hotel: @hotel, room: @room, **fields)
    end
  end
end
