# Makes a service that is responsible to make a single refresh attempt.
# Batch call all combinations in a single request and store every valid rate.
#
# The frequency of theruns will be coordinated by a separate service - RefreshCoordinator
class RateRefresher
  # Setup the available statuses of a refresh
  STATUSES = [
    :success,        # all combination were successfully obtained and stored
    :partial,        # some entries were missing or invalid (only valid ones were stored)
    :failed,         # timeout, error reply or unusable body
    :quota_exceeded, # external rate API refused the call due to Token usage - considered not retryable today
    :unauthorized    # external rate API rejected the token - considered not retryable
  ].freeze

  # Create a Data object to hold the result of the refresh attempt
  # To be used by the Coordinator module to decide whether the attempt was successful, or to retry
  Result = Data.define(:status, :stored_count, :error) do
    def initialize(status:, stored_count:, error:)
      # Perform a status check and rejects unknown statuses.
      raise ArgumentError, "Unknown refresh status: #{status.inspect}" unless STATUSES.include?(status)
      
      super
    end
    
    # Add a status check method based on the available statuses: success?, partial?
    STATUSES.each { |name| define_method(:"#{name}?") { status == name } }

    # Only these can turn out differently on another try.
    def retryable? = partial? || failed?
  end


  def initialize(client: RateApiClient, store: RateStore.new)
    @client = client
    @store = store
  end

  def call(timeout:)
    all_combinations = PricingOptions.all_combinations

    # Validity starts when the request is SENT, so take the time before calling.
    requested_at = Time.current

    # Request the rates from the external API and validate the content
    rates_response = @client.fetch_rates(all_combinations, timeout:)
    rates_validated = validate_rates(rates_response, all_combinations)

    # Store all valid rates into the cache
    @store.write_all(rates_validated, fetched_at: requested_at)

    # Evaluate the status of Refresh result
    # If we have only part of all the rates, the :partial status is not treated as success.
    # The partial result is stored just in case, and a retry request will be performed.
    status = rates_validated.size == all_combinations.size ? :success : :partial
    Result.new(status:, stored_count: rates_validated.size, error: nil)

  # The below errors are caught from the RateApiClient, so no writing happens then (hence count of 0)
  rescue RateApiClient::Unauthorized => e
    Result.new(status: :unauthorized, stored_count: 0, error: e.message)
  rescue RateApiClient::QuotaExceeded => e
    Result.new(status: :quota_exceeded, stored_count: 0, error: e.message)
  rescue RateApiClient::Error => e
    Result.new(status: :failed, stored_count: 0, error: e.message)
  end

  private

  # Validate the rate list we obtained fro the external rate API
  # Only keep rates that have the correct keys and a parseable positive rate as an integer number.
  # The API can process duplciate entries, so we keep only a single (first entry) in such a case.
  def validate_rates(rate_list, combinations)
    requested_combinations = combinations.to_set

    rate_list.filter_map do |rate_obj|
      next unless rate_obj.is_a?(Hash)

      # Prepare the object to be written (all request keys)
      combination = { period: rate_obj["period"], hotel: rate_obj["hotel"], room: rate_obj["room"] }
      # Make sure rate is a valid number
      rate = whole_number(rate_obj["rate"])
      # Add rate to the combination if it exists and is a valid positive number(since rates cannot be negative)
      combination.merge(rate:) if requested_combinations.include?(combination) && rate&.positive?
    # Make sure we keep only uniq combinations of period:hotel:room
    end.uniq { |rate| rate.except(:rate) }
  end

  # Make sure the rate is a number.
  # The external API tests show we get a integer number.
  # API documentations shows a string return, so we do support that as well.
  # Anything else -> nil, including decimals and other formats "1_000"
  # Update method if more formats or decimal support becomes a requirement
  def whole_number(value)
    return value if value.is_a?(Integer)

    value.to_i if value.is_a?(String) && value.match?(/\A\d+\z/)
  end
end
