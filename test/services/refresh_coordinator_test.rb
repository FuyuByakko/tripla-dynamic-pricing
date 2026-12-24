require "test_helper"

class RefreshCoordinatorTest < ActiveSupport::TestCase
  # Stands in for RateRefresher: returns the given statuses in order.
  class FakeRefresherService
    attr_reader :timeouts

    def initialize(*statuses)
      @statuses = statuses
      @timeouts = []
    end

    def call(timeout:)
      @timeouts << timeout
      RateRefresher::Result.new(status: @statuses.shift || :failed, stored_count: 0, error: nil)
    end
  end

  # Choose a fixed slot and calculate the unixtimestamp for it for the tick argument
  DECIDED_SLOT_NR =8_000_000 
  SLOT_START_TIME = Time.zone.at(RefreshCoordinator::INTERVAL * DECIDED_SLOT_NR)

  def coordinator_tick(coordinator, at: SLOT_START_TIME)
    coordinator.tick(now: at)
  end

  test "one successful attempt returns successful result completes the slot" do
    refresher_with_success = FakeRefresherService.new(:success)
    coordinator = RefreshCoordinator.new(refresher: refresher_with_success)

    assert_equal :success, coordinator_tick(coordinator)
    assert_equal [ 15 ], refresher_with_success.timeouts
    # A second call will replythat the slot was already closed
    assert_equal :slot_done, coordinator_tick(coordinator)
  end

  test "retries a failed slot with 15s, 15s, then 120s, then gives up until the next slot" do
    refresher_with_retries = FakeRefresherService.new(:failed, :failed, :failed, :success)
    coordinator = RefreshCoordinator.new(refresher: refresher_with_retries)

    3.times { coordinator_tick(coordinator) }
    assert_equal [ 15, 15, 120 ], refresher_with_retries.timeouts
    # Another attempt on the same slot does not work (exhausted attempts)
    assert_equal :attempts_exhausted, coordinator_tick(coordinator)

    # New slot window can succeed
    assert_equal :success, coordinator_tick(coordinator, at: SLOT_START_TIME + RefreshCoordinator::INTERVAL)
  end

  test "a success on the second attempt (first retry) means the second retry never runs" do
    refresher_with_a_failure = FakeRefresherService.new(:failed, :success)
    coordinator = RefreshCoordinator.new(refresher: refresher_with_a_failure)

    2.times { coordinator_tick(coordinator) }
    assert_equal [ 15, 15 ], refresher_with_a_failure.timeouts

    # Third attempt (second retry) does not run as slot is done
    assert_equal :slot_done, coordinator_tick(coordinator)
  end

  test "a partial refresh is retried" do
    refresher_with_partial = FakeRefresherService.new(:partial, :success)
    coordinator = RefreshCoordinator.new(refresher: refresher_with_partial)

    assert_equal :partial, coordinator_tick(coordinator)
    assert_equal :success, coordinator_tick(coordinator)
  end

  test "does not retry after the quota is exceeded" do
    refresher_with_exceeded_quota = FakeRefresherService.new(:quota_exceeded)
    coordinator = RefreshCoordinator.new(refresher: refresher_with_exceeded_quota)

    assert_equal :quota_exceeded, coordinator_tick(coordinator)
    assert_equal 1, refresher_with_exceeded_quota.timeouts.size
    # Another attempt never runs as slot is done
    assert_equal :slot_done, coordinator_tick(coordinator)
  end

  test "does not retry when the token is rejected" do
    refresher_with_bad_token = FakeRefresherService.new(:unauthorized)
    coordinator = RefreshCoordinator.new(refresher: refresher_with_bad_token)

    assert_equal :unauthorized, coordinator_tick(coordinator)
    assert_equal 1, refresher_with_bad_token.timeouts.size
    # Another attempt never runs as slot is done
    assert_equal :slot_done, coordinator_tick(coordinator)
  end

  test "the retry budget starts again at midnight in the quota time zone" do
    coordinator = RefreshCoordinator.new(refresher: FakeRefresherService.new(:failed))

    travel_to Time.find_zone("Tokyo").parse("2026-12-24 23:58:00") do
      2.times { coordinator_tick(coordinator, at: Time.current) } # first try + one retry
      assert_equal 1, coordinator.retries_used_today
    end

    travel_to Time.find_zone("Tokyo").parse("2026-12-25 00:00:01") do
      assert_equal 0, coordinator.retries_used_today
    end
  end

  test "the quota time zone can differ from the app's" do
    Rails.configuration.x.quota_time_zone = "UTC"
    coordinator = RefreshCoordinator.new(refresher: FakeRefresherService.new(:failed))

    # 23:58 JST and 00:00 JST are both Dec 24 in UTC, so the budget carries on.
    travel_to Time.find_zone("Tokyo").parse("2026-12-24 23:58:00") do
      2.times { coordinator_tick(coordinator, at: Time.current) }
    end
    travel_to Time.find_zone("Tokyo").parse("2026-12-25 00:00:01") do
      assert_equal 1, coordinator.retries_used_today
    end
  ensure
    Rails.configuration.x.quota_time_zone = Rails.configuration.time_zone
  end

  test "stops retrying once the daily retry limit is used up" do
    RedisConnection.client.set("rates:refresh:retries:#{Date.current.iso8601}", RefreshCoordinator::DAILY_RETRY_LIMIT)
    refresher_with_fail = FakeRefresherService.new(:failed)
    coordinator = RefreshCoordinator.new(refresher: refresher_with_fail)

    coordinator_tick(coordinator) # intiial attempt fails
    assert_equal :retry_limit_reached, coordinator_tick(coordinator)
    assert_equal 1, refresher_with_fail.timeouts.size
    assert_equal RefreshCoordinator::DAILY_RETRY_LIMIT, coordinator.retries_used_today # a refused retry is not counted
  end

  test "skips while another process holds the lock" do
    RedisConnection.client.set(RefreshCoordinator::LOCK_KEY, "another-process")
    refresher = FakeRefresherService.new(:success)
    coordinator = RefreshCoordinator.new(refresher:)

    assert_equal :busy, coordinator_tick(coordinator)
    assert_empty refresher.timeouts
  end

  test "two separate refreshers/coordinators running on the same one slot: only one API call is made" do
    first_refresher = FakeRefresherService.new(:success)
    first_coordinator = RefreshCoordinator.new(refresher: first_refresher)
    second_refresher = FakeRefresherService.new(:success)
    second_coordinator = RefreshCoordinator.new(refresher: second_refresher)

    coordinator_tick(first_coordinator)
    coordinator_tick(second_coordinator)

    assert_equal 1, first_refresher.timeouts.size + second_refresher.timeouts.size
  end

  test "after a crash, the next process continues with the attempts left" do
    # A Coordinator process died during attempt 2.
    # Both attempts were counted and registered in Redis expired.
    RedisConnection.client.set("rates:refresh:slot:#{DECIDED_SLOT_NR}:attempts", 2)
  
    refresher = FakeRefresherService.new(:success)
    coordinator = RefreshCoordinator.new(refresher: refresher)

    # Tick defaults to the time equivalent of DECIDED_SLOT_NR
    coordinator_tick(coordinator)

    assert_equal [ 120 ], refresher.timeouts # The long timeout of attempt 3 only
  end

  test "releases the lock after an attempt" do
    coordinator_tick(RefreshCoordinator.new(refresher: FakeRefresherService.new(:failed)))

    assert_not RedisConnection.client.exists?(RefreshCoordinator::LOCK_KEY)
  end

  test "a process that lost the lock changes nothing and calls nothing" do
    refresher = FakeRefresherService.new(:success)
    coordinator = RefreshCoordinator.new(refresher:)

    # Simulate the lock expiring and another process taking it.
    result = coordinator.stub(:extend_lock, false) { coordinator_tick(coordinator) }

    assert_equal :lock_lost, result
    assert_empty refresher.timeouts
    assert_nil RedisConnection.client.get("rates:refresh:slot:#{DECIDED_SLOT_NR}:attempts"), "no attempt should be used up"
  end

  test "the lock gets extended by the owner" do
    token_to_use = "real_token"
    coordinator = RefreshCoordinator.new(refresher: FakeRefresherService.new)
    RedisConnection.client.set(RefreshCoordinator::LOCK_KEY, token_to_use, ex: 15)

    assert_equal true, coordinator.send(:extend_lock, token_to_use, 25)
    assert_equal 25, RedisConnection.client.ttl(RefreshCoordinator::LOCK_KEY)
  end

  test "the lock cannot be extended by a non-owner" do
    coordinator = RefreshCoordinator.new(refresher: FakeRefresherService.new)
    RedisConnection.client.set(RefreshCoordinator::LOCK_KEY, "someone-else", ex: 15)

    assert_not coordinator.send(:extend_lock, "my-token", 130)
    assert_equal 15, RedisConnection.client.ttl(RefreshCoordinator::LOCK_KEY)
  end
end
