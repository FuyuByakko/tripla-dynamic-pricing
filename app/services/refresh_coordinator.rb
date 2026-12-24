# Coordinates when the Rate Refresher attempts runs and retries.
# Makes sure multiple updates/retries do not run concurrently,
# even across any number of refresher processes.
#
# Based on documented assumptions and decisions:
# 
# Refreshes are attempted every 4 minutes (aka we split time into 4-minute slots).
# In each slot:
#   * at most 3 attempts are possibe:
#       - first actual refresh attempt - 15s timeout
#       - second attempt (first retry) - 15s timeout
#       - third attempt (second retry) - 120stimeout, covering for a slow API response
#   * only one attempt runs at a time (Redis lock)
# Retries are capped at 600 TOTAL per day. Reset at midnight per JST.
#
# All progress lives in Redis, so a crashed or restarted Coordinator process carries with the attempts left
class RefreshCoordinator

  # Setup refresh Interval and daily retry limit
  INTERVAL = 4.minutes.to_i
  DAILY_RETRY_LIMIT = 600 # 1000 API request limit - 360 regular refreshes (every 4 minutes) = 640 (narrowed dow to 600)
  # We set the server time in JST.
  # If Rate API qota resets on a different timeline, we can set the value in the environment.
  QUOTA_TIME_ZONE=Rails.configuration.x.quota_time_zone
  # Set the number of retries, and the allowed timeout for each
  # In our case - 3 calls at most, the last one is long (cover the longest response from the API we measured).
  ATTEMPT_TIMEOUTS = [ 15, 15, 120 ].freeze

  # key used to enforce a lock in Redis, so only 1 process can run a refresh attempt
  LOCK_KEY = "rates:refresh:lock".freeze

  # Set default lock timeouts
  # Short lock to decide the next action (check attempts, retry budget, state etc)
  # A crash during this period will delay the next attemp/retry by this time.
  DECIDING_LOCK_SECONDS = 15

  # Set the timeout margin to make sure the lock covers the actual API call, data save to Redis etc.
  # Must cover: API connect, response await (timeout), data check + write to Redis with a safe margin
  LOCK_MARGIN_SECONDS = 10

  # Simple LUA script to release the lock. A regular DEL would delete the active lock regardless.
  # So a parallel process could affect it.
  # This only allows the delete if the caller owns the lock (has the correct token)Deletes the lock only if we still own it.
  # Reference: https://redis.io/docs/latest/develop/clients/patterns/distributed-locks/#correct-implementation-with-a-single-instance
  RELEASE_LOCK_SCRIPT = <<~LUA.freeze
    if redis.call("get", KEYS[1]) == ARGV[1] then
      return redis.call("del", KEYS[1])
    end
    return 0
  LUA

  # Extends the lock only if we still own it.
  # Returns 1 if extended, 0 if the lock expired or now belongs to someone else.
  EXTEND_LOCK_SCRIPT = <<~LUA.freeze
    if redis.call("get", KEYS[1]) == ARGV[1] then
      return redis.call("expire", KEYS[1], ARGV[2])
    end
    return 0
  LUA

  def initialize(refresher: RateRefresher.new, redis: RedisConnection.client)
    @refresher = refresher
    @redis = redis
  end

  # Called every couple of seconds by the refresher loop. Returns a symbol
  # describing what happened, which keeps it easy to test.
  def tick(now: Time.current)
    # Generate a unique token to use for the lock - identify the process - owner of the lock!
    token = SecureRandom.uuid
  
    # Attempt to set a lock (if the key does not exist)
    # If a differenct process already has a lock on the current refresh time slot - do nothing 
    # If an attempt to refresh is needed, the lock is extended
    return :busy unless @redis.set(LOCK_KEY, token, nx: true, ex: DECIDING_LOCK_SECONDS)

    # Get the unique value for the curent refresh window
    # in our case the number of the current 4 minute window based on unixtime.
    time_slot = now.to_i / INTERVAL
    begin
      use_slot(time_slot, token)
    ensure
      # Whether the process succeeds or errors out, release the lock so that the next processes tick can access the slot.
      @redis.eval(RELEASE_LOCK_SCRIPT, keys: [ LOCK_KEY ], argv: [ token ])
    end
  end

  def retries_used_today
    @redis.get(retries_key).to_i
  end

  private

  def use_slot(slot, token)
    # If the current slot is complete (either successfully, or with used up retries), do nothing
    return :slot_done if @redis.exists?(slot_key(slot, "done"))

    # Check the finished attempts, and see if we have any left
    attempt_nr = @redis.get(slot_key(slot, "attempts")).to_i + 1
    # Check the current slot status, and close it with a corresponding status if we used up all the attempts
    # Check refresh attempts for the individual slot (3 total: 1 regular + 2 retries)
    return complete_slot(slot, :attempts_exhausted) if attempt_nr > ATTEMPT_TIMEOUTS.size
    
    # Select the timeout for the APi request corresponding to the attempt nr
    timeout = ATTEMPT_TIMEOUTS[attempt_nr - 1]

    # Confirm we still own the lock for the slot before proceeding and extend it if so
    # If we lost the lock during the decision flow, another process already owns it and will handle the attempt.
    # Leave the slot closing to that process as well
    return :lock_lost unless extend_lock(token, timeout + LOCK_MARGIN_SECONDS)

    # Check the retry against the total Retry budget (attempt > 1 to ensure that we only check retries, and not the first regular attempt)
    return complete_slot(slot, :retry_limit_reached) if attempt_nr > 1 && !use_retry_from_budget
    
    # At this point we know that a refresh attempt can be done

    # Increment the attempt nr in Redis, so a crash mid-call still counts. Set expiration
    @redis.incr(slot_key(slot, "attempts"))
    @redis.expire(slot_key(slot, "attempts"), INTERVAL * 2)

    result = attempt_refresh(slot:, attempt_nr:, timeout:)
    # Any non-retryable result (success, rejected or used up token) ends the slot, to not waste requests.
    complete_slot(slot, result.status) unless result.retryable?

    # In case of a retryable error, the slot remains open for another tick/attempt
    result.status
  end

  def slot_key(slot, name) = "rates:refresh:slot:#{slot}:#{name}"

  # Set "done" as the slot status and ad a reason for reference. Keep record for a few refresh windows
  def complete_slot(slot, reason)
    @redis.set(slot_key(slot, "done"), reason, ex: INTERVAL * 2)

    # Log the outcome for every slot. Anything but success is a warning if alerts are needed.
    log_level = reason == :success ? :info : :warn
    StructuredLog.public_send(log_level, StructuredLog::Events::SLOT_CLOSED, slot:, reason:)

    reason
  end

  def extend_lock(token, seconds)
    @redis.eval(EXTEND_LOCK_SCRIPT, keys: [ LOCK_KEY ], argv: [ token, seconds ]) == 1
  end

  def attempt_refresh(slot:, attempt_nr:, timeout:)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = @refresher.call(timeout:)
    duration_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
    
    # Log the attempt result
    log_level = result.status == :success ? :info : :warn
    StructuredLog.public_send(
      log_level,
      StructuredLog::Events::REFRESH_ATTEMPT,
      slot:, attempt_nr:, timeout:, duration_ms:, status: result.status,
      stored_count: result.stored_count, error: result.error
    )

    result
  end

  # Check and increment the current retry counter.
  # Return false if the retry budget is used up.
  def use_retry_from_budget
    # Checking the current retries counter.
    return false if retries_used_today >= DAILY_RETRY_LIMIT

    used = @redis.incr(retries_key) # INCR on a missing key starts it at 0, so the first retry gives 1
    @redis.expire(retries_key, 2.days.to_i) if used == 1
    true
  end

  # Retry keys are set based on the date value, so new day will create a new key - resetting the limit
  def retries_key = "rates:refresh:retries:#{quota_date.iso8601}"

  # The retry budget's "day" reset should be matching the rate APi's time.
  # Default to the system time in JST, but allow to set explcit timezone through environment variables
  def quota_date
    Time.current.in_time_zone(Rails.configuration.x.quota_time_zone).to_date
  end
end
