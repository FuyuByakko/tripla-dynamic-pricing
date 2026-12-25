Rails.application.routes.draw do
  # Liveness: Rails native method - the app has booted (used by the Docker healthcheck).
  get "up", to: "rails/health#show"
  # Readiness and rate freshness (covered by HealthController).
  get "health", to: "health#show"

  # JSON for every response under /api, including Rails' own 404/500 pages
  namespace :api, defaults: { format: :json } do
    namespace :v1 do
      get "/pricing", to: "pricing#index"
    end
  end
end
