ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"
require "minitest/mock"

class ActiveSupport::TestCase
  # Run tests in parallel with specified workers
  parallelize(workers: 1)

  # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
  fixtures :all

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
