# The app's shared Redis client.
#
# A small pool gives each Puma thread its own connection.
# Each client has one connection behind a mutex.
# As recommended by: https://github.com/redis/redis-rb#connection-pooling-and-thread-safety
# The wrapper behaves like a normal Redis client (redis.get, redis.set, ...).
module RedisConnection
  TIMEOUT_SECONDS = 0.5 # average reply is under a millisecond, so 0.5s is several magnitudes larger
  # The actual delay would be double (~1s) as Redis rb reconnects once automatically

  def self.client
    @client ||= ConnectionPool::Wrapper.new(size: ENV.fetch("RAILS_MAX_THREADS", 5).to_i) do
      Redis.new(url: ENV.fetch("REDIS_URL"), timeout: TIMEOUT_SECONDS)
    end
  end
end
