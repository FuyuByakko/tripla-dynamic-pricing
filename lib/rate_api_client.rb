# Client for the pricing model (tripladev/rate-api).
#
# Currently this service will be used only internally by a scheduled process,
# so external callers never see the raised errors.
class RateApiClient
  include HTTParty
  headers "Content-Type" => "application/json"
  
  # Setup errors for requests
  class Error < StandardError; end
  class Timeout < Error; end
  # HTTP 401/403: the external API request missing token or rejected it
  class Unauthorized < Error; end
  # HTTP 429: the token's daily limit is used up
  class QuotaExceeded < Error; end
  # to handle unclear cases, where the server returns 2xx, but the body is not a usable rates list
  class InvalidResponse < Error; end

  # Setup consts
  OPEN_TIMEOUT_SECONDS = 2 #timeout for connection establishment

  # Keep the old method for now since it is setup in the controller
  def self.get_rate(period:, hotel:, room:)
    params = {
      attributes: [
        {
          period: period,
          hotel: hotel,
          room: room
        }
      ]
    }.to_json
    self.post("/pricing", body: params)
  end

  # Input:
  # - combinations: [{ period:, hotel:, room: }, ...] (primarily from the PricingOptions model)
  # - timeout: time (in seconds) to wait for the external API response once connected
  # Returns the external API's "rates" array as-is. Validation of each entry is done in the caller.
  def self.fetch_rates(combinations, timeout:)
  
    req_base_uri = ENV.fetch('RATE_API_URL')
    req_headers = { 'token' => ENV.fetch('RATE_API_TOKEN') }
    req_body = { attributes: combinations }.to_json

    # Read_timeout does completely not block a slow reply (receiving small portions)
    # https://www.rubydoc.info/stdlib/net/Net%2FHTTP:read_timeout
    # Set an outer timeout (Timeout.timeout) that would cap the whole call,
    # interrupting the running code.
    # We do not set explicit locks here, and HTTParty recreates a new connection on each call,
    # so even on a timeout trigger, we do not run the risk of reusing anything.

    response = ::Timeout.timeout(OPEN_TIMEOUT_SECONDS + timeout) do
      post(
        "/pricing",
        # Read at call time, not when the class loads, so config changes and
        # tests never depend on load order.
        base_uri: req_base_uri,
        headers: req_headers,
        body: req_body,
        # Set connection (open), req sending (write) and response wait (read) timeouts
        open_timeout: OPEN_TIMEOUT_SECONDS,
        write_timeout: OPEN_TIMEOUT_SECONDS,
        read_timeout: timeout
      )
    end

    # At this stage connection is established, and we get a response from the server (can still be errors)
    parse_rates_response(response)
  
  rescue Net::OpenTimeout, Net::WriteTimeout, Net::ReadTimeout, ::Timeout::Error
    raise Timeout, "External pricing API did not respond within set timeout of #{timeout}s"
  rescue SocketError, SystemCallError => e
    raise Error, "Could not reach the external pricing API: #{e.message}"
  end

  def self.parse_rates_response(response)
    # Handle some known errors:
    # - API Token missing or invalid 
    raise Unauthorized, "External pricing API token rejected - #{error_message(response)} (#{response.code})" if response.code.in?([ 401, 403 ])    
    # - API Token use exceeded 
    raise QuotaExceeded, error_message(response) if response.code == 429
    # - Other known/unknow errors (intermittent issue, internal error as per examples in docs) 
    raise Error, "External pricing API returned #{response.code}: #{error_message(response)}" unless response.success?

    # A 2xx reply is NOT guaranteed to be safe: the external pricing API can report errors with a 200
    # Try to parse the JSON object and get the rates array.
    # Precise data check is to be done on the caller side.
    rates_list = parse_json(response.body)&.dig("rates")
    raise InvalidResponse, "External pricing API reply has no rates to parse: #{error_message(response)}" unless rates_list.is_a?(Array)

    rates_list
  end

  # As per current tests - the response has two error shapes. Try to set one.
  # - {"error": "..."}
  # - {"message": "...", "status": "error"}.
  def self.error_message(response)
    body = parse_json(response.body)
    body&.dig("error") || body&.dig("message") || "no error details"
  end

  # Returns a Hash, or nil when the body is not a JSON object.
  def self.parse_json(response_body)
    parsed_body = JSON.parse(response_body.to_s)
    parsed_body if parsed_body.is_a?(Hash)
  rescue JSON::ParserError
    # We swallow the actual JSON parse error, since the result is the same - a response that cannot be handled
    nil
  end

  private_class_method :parse_rates_response, :error_message, :parse_json
end
