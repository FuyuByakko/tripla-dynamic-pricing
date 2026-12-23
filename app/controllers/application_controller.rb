class ApplicationController < ActionController::API
  # Set first, so even rejected requests can be traced in the logs.
  before_action { Current.request_id = request.request_id }

  include ApiKeyAuthentication
end
