ENV["RAILS_ENV"] ||= "test"
# Use separate Redis database for testing and flush it before each test
ENV["REDIS_URL"] = ENV.fetch("TEST_REDIS_URL", "redis://redis:6379/15")

require_relative "../config/environment"
abort "Tests must run with RAILS_ENV=test (got #{Rails.env})." unless Rails.env.test?
require "rails/test_help"
require "minitest/mock"

class ActiveSupport::TestCase
  # Tests share one Redis instance, so they must not run in parallel.
  parallelize(workers: 1)

  # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
  fixtures :all

  # Flush the Redis DB before each test 
  setup { RedisConnection.client.flushdb }
  # Add more helper methods to be used by all tests here...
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
