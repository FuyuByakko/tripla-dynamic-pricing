# Requires clients to send `Authorization: Bearer <api key>`.
# All controllers should validate the API key before any further information is revealed (for ex. allowed params)
#
# We keep only SHA-256 digests of accepted keys (API_KEY_DIGESTS),
# so the keys themselves never appear in config, env files or logs.
# Several digests can be configured at once, so a key can be rotated without downtime.
module ApiKeyAuthentication
  extend ActiveSupport::Concern
  include ActionController::HttpAuthentication::Token::ControllerMethods

  included do
    before_action :require_api_key
  end

  private

  def require_api_key
    return if authenticate_with_http_token { |token, _options| valid_api_key?(token) }

    response.set_header("WWW-Authenticate", 'Bearer realm="pricing"')
    render json: { error: "Missing or invalid API key" }, status: :unauthorized
  end

  def valid_api_key?(token)
    digest = Digest::SHA256.hexdigest(token)
    # secure_compare takes the same time whether or not the digests match,
    # so response timing cannot be used to guess a key.
    Rails.configuration.x.api_key_digests.any? do |allowed|
      ActiveSupport::SecurityUtils.secure_compare(allowed, digest)
    end
  end
end
