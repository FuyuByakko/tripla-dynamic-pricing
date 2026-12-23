# Setup a logger library (as a simple start for gathering data for future analytics
#
# Writes one JSON object per log line, e.g.
#   {"event":"pricing.lookup","request_id":"7f3c...","period":"Summer",...,"outcome":"hit"}
# Any log tool can search them and turn them into metrics and alerts.
#
# Add the request id for better traceability.
module StructuredLog

  # List of Every event the app logs, e.g. StructuredLog::Events::PRICING_LOOKUP.
  # A mistyped constant raises NameError, so typos are caught by the tests.
  module Events
    PRICING_LOOKUP = "pricing.lookup".freeze
    REFRESH_ATTEMPT = "rates.refresh_attempt".freeze
    SLOT_GIVEN_UP = "rates.slot_given_up".freeze
    REFRESHER_STARTED = "rates.refresher_started".freeze
    REFRESHER_STOPPED = "rates.refresher_stopped".freeze
    REFRESHER_ERROR = "rates.refresher_error".freeze
  end

  def self.info(event, **fields) = write(:info, event, fields)
  def self.warn(event, **fields) = write(:warn, event, fields)
  def self.error(event, **fields) = write(:error, event, fields)

  def self.write(level, event, fields)
    Rails.logger.public_send(level, { event:, request_id: Current.request_id, **fields }.compact.to_json)
  end
  private_class_method :write
end
