# Use Rails' CurrentAttributes and make the request_id available to the logger.
# It becomes available anywhere during a request without passing it through every method.
# Rails resets them automatically after each request.
class Current < ActiveSupport::CurrentAttributes
  attribute :request_id
end
