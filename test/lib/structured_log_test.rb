require "test_helper"

class StructuredLogTest < ActiveSupport::TestCase
  setup do
    @output = StringIO.new
    @original_logger = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(@output)
  end

  teardown { Rails.logger = @original_logger }

  test "writes one JSON line with the event, request id and fields, leaving out empty ones" do
    Current.set(request_id: "req-1") do
      StructuredLog.warn(StructuredLog::Events::PRICING_LOOKUP, period: "Summer", error: nil)
    end

    assert_equal({ "event" => "pricing.lookup", "request_id" => "req-1", "period" => "Summer" }, JSON.parse(@output.string))
  end
end
