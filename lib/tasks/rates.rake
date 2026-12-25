namespace :rates do
  desc "Run the RefreshCoordinator to keep rates fresh until stopped (runs in a separate container)"
  task refresher: :environment do
    # Stop right away with a clear message if the Rate API settings are missing.
    missing = %w[RATE_API_URL RATE_API_TOKEN].select { |name| ENV[name].blank? }
    abort "Missing environment variables: #{missing.join(', ')}" if missing.any?

    # Coordinator tries a window every tick_window seconds.
    # The shorter the value - the sooner a retry starts (vurrently about 2 seconds) after a failure.
    # However, the lock/status check frequency also increases.
    tick_window = 2
    # In case of an unexpected error(like Redis being down temporarily) wait for longer.
    error_pause_seconds = 5

    # Finish the current tick on docker stop instead of dying mid-write.
    stopping = false
    %w[INT TERM].each { |signal| Signal.trap(signal) { stopping = true } }

    coordinator = RefreshCoordinator.new
    StructuredLog.info(StructuredLog::Events::REFRESHER_STARTED, pid: Process.pid)

    until stopping
      begin
        coordinator.tick
        sleep tick_window
      rescue StandardError => e
        # E.g. Redis is down. Log and keep going
        # Depending on error, Cache might be not available, so no where to store rates
        StructuredLog.error(StructuredLog::Events::REFRESHER_ERROR, error: e.class.name, message: e.message)
        sleep error_pause_seconds
      end
    end

    StructuredLog.info(StructuredLog::Events::REFRESHER_STOPPED, pid: Process.pid)
  end
end
