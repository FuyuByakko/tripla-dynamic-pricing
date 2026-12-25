# Design: Dynamic Pricing Proxy

This document records the main design decisions for the created services: the problems solved, options considered, what was chosen and the tradeoffs.
More detailed notes, more options and the thought process behind them, see [NOTES_AND_DESIGN.md](./NOTES_AND_DESIGN.md).

## 1. Created components

| Component | File | Job |
|---|---|---|
| `PricingOptions` | `app/models/pricing_options.rb` | List of valid values, generates the possible (36) combinations |
| `RateStore` | `app/models/rate_store.rb` | Redis cache store, holding rates with a 5-minute validity |
| `RateApiClient` | `lib/rate_api_client.rb` | the model call: timeouts, typed errors |
| `RateRefresher` | `app/services/rate_refresher.rb` | Handle the API request calling and data write: one refresh attempt, entry validation |
| `RefreshCoordinator` | `app/services/refresh_coordinator.rb` | Organise the RateRefresh work: slots, retry ladder, daily cap, lock |
| `PricingService` | `app/services/api/v1/pricing_service.rb` | Service handling incoming request calls - retrieve rates from the store |
| `ApiKeyAuthentication` | `app/controllers/concerns/api_key_authentication.rb` | Bearer key check |
| `StructuredLog` | `lib/structured_log.rb` | JSON log lines with fixed event names |
| `HealthController` | `app/controllers/health_controller.rb` | freshness and retry usage |

Findings and decisions on operations:

| Number | Value | Why |
|---|---|---|
| Combinations | 36 (4 periods × 3 hotels × 3 rooms) | fits in one batch call |
| Refresh slot | 240 s | 60 s of slack before the 300 s validity runs out |
| Regular calls per day | 360 | one per slot, independent of traffic |
| Retry cap per day | 600 | 360 + 600 = 960, under the 1,000 quota |
| Attempts per slot | 3 (15 s, 15 s, 120 s) | fast retry first, then a patient one |

## 2. Decisions

### D1. Never call the model on the request path

- **Problem:** 10,000+ requests a day against a 1,000-call quota, plus a slow and unreliable model.
- **Options:** (a) call per request; (b) call per request with a short cache (lazy refresh); (c) refresh on a schedule and serve only from the cache.
- **Decision:** (c).
- **Why:** model usage becomes independent of traffic (360 calls a day for 10k or 1M requests), request latency is a Redis read, and a slow model never makes a client wait. With (b), traffic spikes and expiry races still drive calls, and the first client after expiry waits on the model.
- **Trade-off:** we fetch prices nobody asks for. With 36 combinations in one call, that costs nothing.

### D2. One batch call for all 36 combinations

- **Problem:** 36 separate calls per refresh would be 12,960 a day.
- **Decision:** the model's `attributes` list takes all 36 at once, so one call per refresh.
- **Trade-off:** a partial reply has to be handled. Valid entries are stored, the attempt counts as `:partial`, and it's retried.

### D3. Freshness: validity counts from when the request was *sent*

- **Problem:** "never older than 5 minutes" has to hold even when the model takes 2 minutes to answer.
- **Decision:** `fetched_at` is taken **before** the call, and each key gets an absolute expiry (`EXAT fetched_at + 300`). On top of that, every read re-checks the expiry. Times are whole Unix seconds, rounded down.
- **Why:** a slow reply can't extend a price's life, and Redis drops expired keys on its own.
- **Trade-off:** a price may expire up to 1 second early, but never late.

### D4. Refresh schedule, retries and quota budget

- **Problem:** the model fails often (about 17% in my measurements), and retries must never exhaust the daily quota.
- **Options:** fixed retries with backoff; unlimited retries; a per-slot ladder with a daily cap.
- **Decision:**
  - Time is split into 4-minute slots (`unix_time / 240`), so every instance computes the same slot without talking to the others.
  - Each slot gets at most 3 attempts with read timeouts of **15 s, 15 s and 120 s**.
  - Retries (attempts 2 and 3) draw from a **daily budget of 600**. First attempts are always allowed, so a bad day can't block regular refreshes.
  - **429** (quota gone) and **401/403** (bad token) end the slot at once, since retrying can't help.
  - Attempts are counted **before** the call, because a call we gave up on probably still counted against the quota.
- **Why:** at most 960 calls a day in the worst case. Usually one call per slot.
- **Trade-off:** if all 3 attempts fail (which is unlikely), there is no fresh price for about 3 minutes (503s until the next slot). The budget's day follows `QUOTA_TIME_ZONE` (default: the app's zone, JST) because the model's reset time is unknown.

### D5. Scheduler: a small Ruby loop in its own container

- **Problem:** something has to run every few seconds and survive restarts.
- **Options:** cron; Sidekiq + sidekiq-cron; Solid Queue recurring jobs; a dedicated loop (`rake rates:refresher`).
- **Decision:** a dedicated loop that ticks every 2 seconds and asks the coordinator whether work is due.
- **Why:** the retry rules are specific (per-slot ladder, daily cap, stop on 429), and a job framework's own retries would have to be turned off and re-implemented anyway. No extra infrastructure beyond Redis. The loop is 20 lines, and all of the logic lives in a tested class.
- **Trade-off:** we own the loop. **Reconsider** if more background jobs appear; then a job framework pays for itself.

### D6. Coordination across instances: a Redis lock, with all progress in Redis

- **Problem:** several refreshers (scaling or deploy overlap) must never call the model for the same slot twice, and a crash must not lose progress.
- **Decision:**
  - The lock is `SET NX` with a random token and a short TTL (15 s) while deciding, extended to `timeout + 10 s` right before the call.
  - Extending and releasing go through tiny Lua scripts that only act **if the token is still ours** (the pattern from the Redis docs). A process that lost its lock changes nothing and calls nothing.
  - Slot progress (`attempts`, `done`) and the daily retry counter live in Redis, so any instance can continue where another one stopped.
- **Why:** correct with one Redis instance and no extra components. A crash costs at most one lock lifetime.
- **Trade-off:** if a process freezes longer than its lock, two calls can overlap once. That's still within the per-slot and daily caps. Redlock (multiple Redis masters) would be overkill here.

### D7. Storage: Redis, with AOF persistence

- **Problem:** rates, the lock and the counters must be shared by every instance.
- **Options:** in-process memory; SQLite; `Rails.cache`; Redis.
- **Decision:** Redis via a small connection pool (0.5 s timeout), with **AOF persistence** (`appendfsync everysec`) on a Docker volume.
- **Why:** shared, atomic counters and locks, and built-in expiry. `Rails.cache` hides connection errors (we need them to answer 503 quickly) and has no locks. Memory and SQLite aren't shared across instances. Persistence keeps the **retry budget** across a Redis restart. Without it, a restart late in a bad day could hand out another 600 retries.
- **Trade-off:** Redis is a single point of failure. In production, run it with a replica or as a managed service.

### D8. Behavior when no price is available

- **Problem:** what should a client get if there's no valid price (model down, Redis down)?
- **Options:** serve a stale price; 200 with `null`; 500; 503.
- **Decision:** **503** with `Retry-After: 20` and a short generic message. A stale price is never served.
- **Why:** a stale price breaks the 5-minute rule. 503 is honest ("temporary"), and well-behaved clients retry. The internal reason (miss vs Redis down) goes to the logs, not to clients.
- **Trade-off:** an outage longer than about 5 minutes is visible to clients.

### D9. A defensive model client

- **Problem:** the model hangs, answers late, returns errors with HTTP 200, sends rates as numbers or strings, repeats combinations, and so on.
- **Decision:**
  - **Timeouts:** each request sets explicit limits: 2s to connect and to send, plus the attempt's read timeout (15s or 120s). Additionally, since `read_timeout` does not limit the whole reply, the request is wrapped by an outer `Timeout.timeout()` cap. This cap completely interrupts the request if it goes longer than the set limit, making sure we never break our lock limitations. The lock lasts `timeout + 10 s`, so it outlives the call. 
  - **Typed errors:** Set explicit `Timeout`, `QuotaExceeded`, `Unauthorized`, `InvalidResponse`, all under one `RateApiClient::Error`.
  - **Validation:** the client checks the reply's shape (JSON with a `rates` list). The refresher checks every entry: a known combination, a positive whole-number price (`74600` or `"74600"`, never `12.5` or `"0x1A"`), and the first one wins on duplicates (the model does return the same combination twice, with different prices).
- **Why:** every failure mode has a defined outcome and a test. Model error text is logged, never passed on to clients.

### D10. Authentication: API keys, stored as SHA-256 digests

- **Problem:** the endpoint was open.
- **Decision:** `Authorization: Bearer <key>`. Only SHA-256 digests are configured (`API_KEY_DIGESTS`), compared in constant time. Several digests at once allow rotation without downtime. `/health` and `/up` stay open and expose no prices.
- **Why:** simple, standard and safe to store in config. A leaked config doesn't leak keys.
- **Trade-off:** no per-client quotas or scopes. That would come with an API gateway.

- **Note** To create a new key and its hash:
```bash
KEY=$(openssl rand -hex 32)
printf %s "$KEY" | sha256sum   # use the 64 characters, without the trailing " -"
```

Add the digest(sha-sum) to the `API_KEY_DIGESTS` ENV variable (comma separated), and provide the key to the client.

### D11. Observability: structured logs and `/health`

- **Decision:**
  - One JSON log line per event, with a fixed set of event names (`StructuredLog::Events`): a lookup with its outcome and remaining validity, each refresh attempt with its duration and status, and one line per slot.
  - `/health` reports `ok` / `degraded` (200), or `down` (503) when Redis is unreachable or no rates are left. It also shows the number of valid rates, the oldest rate's age and the retries used today.
- **Why:** answers "is it fresh?" and "are we burning quota?" without extra tools.
- **Next:** lograge for Rails' own request lines; an error tracker; metrics export.

## 3. Failure behavior

| Situation | Clients get | Refresher does |
|---|---|---|
| Model slow (under 15 s) or answers on a retry | fresh prices | logs the failed attempt, retries within ~2 s |
| Model down all slot | 503 once prices expire (~3 min) | 3 attempts, then waits for the next slot |
| 429 quota exceeded | 503 once prices expire | ends the slot, tries again next slot |
| Token rejected (401/403) | 503 once prices expire | ends the slot, logs a warning |
| Partial or invalid reply | the valid prices | stores what's valid, retries the rest |
| Redis down | 503 in milliseconds | never calls the model (nowhere to store) |
| Refresher crashed | prices until expiry | another instance or the restart continues the slot |
| Two or more refreshers | no difference | only the lock holder calls |

## 4. Known limitations and next steps

- **Redis is a single point of failure.** Next: a replica or managed Redis, and possibly an in-memory fallback of the last valid prices.
- **About 3 minutes without prices** if a whole slot fails. Roughly twice a day at the measured failure rate.
- **A cancelled call isn't cancelled at the model.** We assume it still counts against the quota.
- **A crash mid-call uses up that attempt** (the ladder becomes 15 s → 120 s). Fixable with separate `calls` / `completed` counters if it matters.
- **Clock-based slots** rely on roughly synced clocks (NTP). The lock still prevents overlap if one clock is off.
- **Production config:** `RAILS_ENV=production`, `SECRET_KEY_BASE`, the API key digests and the model token from a secret store, and `/up` and `/health` excluded from `force_ssl`.

## 5. Open questions for the model team

1. When does the 1,000-call quota reset, and in which time zone? (Sets `QUOTA_TIME_ZONE`.)
2. Do failed or timed-out calls count against the quota?
3. Is a price a whole number in yen, always? (The validation assumes yes.)
