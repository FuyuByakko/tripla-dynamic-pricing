ENV["RAILS_ENV"] ||= "test"
# Use separate Redis database for testing and flush it before each test
ENV["REDIS_URL"] = ENV.fetch("TEST_REDIS_URL", "redis://redis:6379/15")
# Never call the real RATE API - every HTTP call in tests is stubbed with WebMock.
ENV["RATE_API_URL"] = "http://rate-api.test"
ENV["RATE_API_TOKEN"] = "test-token"

require_relative "../config/environment"
abort "Tests must run with RAILS_ENV=test (got #{Rails.env})." unless Rails.env.test?
require "rails/test_help"
require "minitest/mock"
require "webmock/minitest"

class ActiveSupport::TestCase
  # Tests share one Redis instance, so they must not run in parallel.
  parallelize(workers: 1)

  # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
  fixtures :all

  # Flush the Redis DB before each test 
  setup { RedisConnection.client.flushdb }

  # Helper methods
  def store_rate(rate:, period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom", fetched_at: Time.current)
    RateStore.new.write_all([ { period:, hotel:, room:, rate: } ], fetched_at:)
  end
end

class ActionDispatch::IntegrationTest
  TEST_API_KEY = "52a6a629f59e8e4ab57e47386d223b9f6bc811962860e66c5bee6263542523ef".freeze

  setup do
    @original_digests = Rails.configuration.x.api_key_digests
    Rails.configuration.x.api_key_digests = [ Digest::SHA256.hexdigest(TEST_API_KEY) ]
  end

  teardown { Rails.configuration.x.api_key_digests = @original_digests }

  def auth_headers(key = TEST_API_KEY)
    { "Authorization" => "Bearer #{key}" }
  end
end
