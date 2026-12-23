Rails.application.routes.draw do
  # JSON for every response under /api, including Rails' own 404/500 pages
  namespace :api, defaults: { format: :json } do
    namespace :v1 do
      get '/pricing', to: 'pricing#index'
    end
  end
end
