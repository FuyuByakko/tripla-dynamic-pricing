require_relative "boot"

require "rails"
# Pick the frameworks you want:
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
# require "active_storage/engine"
require "action_controller/railtie"
# require "action_mailer/railtie"
# require "action_mailbox/engine"
# require "action_text/engine"
require "action_view/railtie"
require "action_cable/engine"
# require "rails/test_unit/railtie"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module Interview
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 7.1

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks])

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")

    # Only loads a smaller set of middleware suitable for API only apps.
    # Middleware like session, flash, cookies can be added back manually.
    # Skip views, helpers and assets when generating a new resource.
    config.api_only = true

    # Set the rails server time to JST.
    # Will appear in logs and JSON.
    config.time_zone = "Tokyo"

    # Setup SHA-256 digests of accepted API keys, comma separated (see ApiKeyAuthentication).
    # Empty means every request is rejected, which is the safe default.
    config.x.api_key_digests = ENV.fetch("API_KEY_DIGESTS", "").split(",").map(&:strip).reject(&:empty?)

    # Timezone to correctly set the Rate APIs refresh token reset.
    # Defaults to the app's time zone. Checked here so a typo stops the app at boot instead of breaking every refresh.
    config.x.quota_time_zone = ENV.fetch("QUOTA_TIME_ZONE", config.time_zone)
    raise ArgumentError, "Unknown QUOTA_TIME_ZONE: #{config.x.quota_time_zone}" unless ActiveSupport::TimeZone[config.x.quota_time_zone]
  end
end
