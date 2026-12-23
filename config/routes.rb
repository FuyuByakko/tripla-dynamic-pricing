Rails.application.routes.draw do
  # Liveness: Rail's native method - the app has booted (used by the Docker healthcheck).
  get "up", to: "rails/health#show"
  # Readiness and rate freshness (covered by HealthHealthController_controller).
  get "health", to: "health#show"

  # JSON for every response under /api, including Rails' own 404/500 pages,
  # even when the client sends no Accept header (curl, most HTTP libraries).
  namespace :api, defaults: { format: :json } do
    namespace :v1 do
      get '/pricing', to: 'pricing#index'
    end
  end

  # JSON for every response under /api, including Rails' own 404/500 pages
  namespace :api, defaults: { format: :json } do
    namespace :v1 do
      get '/pricing', to: 'pricing#index'
    end
  end
end
