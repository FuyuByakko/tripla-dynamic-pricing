# Provide health and freshness metrics for load balancers, uptime checks and alerts.
# Not hidden behind the API key.
# Exposes only counts and ages, no actual rates.
#
# When every combination has a valid rate, service is treated as healthy (Status: 200, Body: "Status: ok")
# Partial rate coverage is a retryable state, so missing rates will be treated as degraded (Status: 200, Body: "Status: degraded")
# No rates or Redis down are treated as service unavailable (Status: 503)
class HealthController < ActionController::API
  def show
    store = RateStore.new
    expected_combinations = PricingOptions.all_combinations
    existing_rates = expected_combinations.filter_map { |combination| store.read(**combination) }
    healthy = existing_rates.size == expected_combinations.size

    #If we have NO valid rates, the service will be considered unavailable
    return render status: :service_unavailable, json: { status: "down", error: "No rates available" } if existing_rates.empty?

    render status: :ok, json: {
      status: healthy ? "ok" : "degraded",
      valid_rates_count: existing_rates.size,
      expected_rates_count: expected_combinations.size,
      oldest_rate_age_seconds: existing_rates.map(&:age).max&.round(1),
      # To Add when refresh coordinator is in place
    #   retries_used_today: RefreshCoordinator.new.retries_used_today
    }
  rescue Redis::BaseError
    render status: :service_unavailable, json: { status: "down", error: "Rate store unavailable" }
  end
end
