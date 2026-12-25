# Dynamic Pricing Proxy

[![CI](https://github.com/FuyuByakko/tripla-dynamic-pricing/actions/workflows/ci.yml/badge.svg)](https://github.com/FuyuByakko/tripla-dynamic-pricing/actions/workflows/ci.yml)

A Rails API that serves hotel room prices from an expensive pricing model, without ever serving a price older than 5 minutes and without exceeding the model's 1,000 calls per day, at 10,000+ client requests per day.
Reference: https://github.com/umami-dev/interview/tree/main/dynamic-pricing

## 1. The problem in one paragraph

Clients ask for the price of one room (`period`, `hotel`, `room`). Prices come from an expensive pricing model that allows **1,000 calls per day per token**, is sometimes slow or fails, and returns errors in several shapes (sometimes with HTTP 200).

### Requirements
- A price is never older than **5 minutes**, counted from when the model was asked.
- At least **10,000 requests/day** with a **single model token** (1,000 calls/day).
- The model can be slow, fail, or report errors with HTTP 200: clients still get clear, predictable answers.

### Assumptions
- Prices are whole numbers (`74600` or `"74600"`); anything else is rejected.
- If the model returns the same combination twice, the first price is used.
- The model's quota resets at midnight in `QUOTA_TIME_ZONE` (default: the app's zone, JST). The real reset time is still to be confirmed.
- A call we gave up on (timeout) still counts against the model's quota.

### TLDR: How the requirements are met

| Requirement | How | Details |
|---|---|---|
| Rate never older than 5 min | Validity counts from when the request was sent; keys expire at a fixed time (EXAT) and every read re-checks it | [D3](docs/DESIGN.md#d3-freshness-validity-counts-from-when-the-request-was-sent) |
| 10,000+ requests/day, 1 token | Requests are served only from Redis; one batch call every 4 min = 360 calls/day (max 960 with retries), whatever the traffic | [D1](docs/DESIGN.md#d1-never-call-the-model-on-the-request-path), [D2](docs/DESIGN.md#d2-one-batch-call-for-all-36-combinations), [D4](docs/DESIGN.md#d4-refresh-schedule-retries-and-quota-budget) |
| Slow or failing model | Timeouts, typed errors, retry ladder with a daily cap, 503 + `Retry-After` instead of a stale price | [D8](docs/DESIGN.md#d8-behavior-when-no-price-is-available), [D9](docs/DESIGN.md#d9-a-defensive-model-client), [failure table](docs/DESIGN.md#3-failure-behavior) |
| Descriptive errors | Every error is JSON `{"error": "..."}` with a clear message; internal details stay in the logs | [Responses](#get-apiv1pricing-responses) |
| Clean, testable code | Small classes, dependencies passed in, 70 tests, RuboCop | [Tests](#running-tests) |

## 2. Architecture at a glance

```mermaid
flowchart LR
  C[Clients] -->|Bearer key| W["Web app<br/>/api/v1/pricing, /health"]
  W -->|read only| R[("Redis<br/>rates, lock, counters")]
  F["Refresher<br/>rake rates:refresher"] -->|write| R
  F -->|"1 batch call (36) every 4 min"| M["Pricing model<br/>1,000 calls/day"]
```

- **Request path:** `PricingController` → `PricingService` → `RateStore` → 200, or 503 with `Retry-After`. It never calls the model.
- **Refresh path:** `rates:refresher` loop → `RefreshCoordinator` (slots, retries, lock) → `RateRefresher` (one attempt, validation) → `RateApiClient` (HTTP) → `RateStore`.
- **Rate refresh and requests:** The rate of refreshing prices is fixed (360 total requests + up to a maximum of 600 retries). With this our rate refreshing is completely decoupled from the incoming request volumes. We can support more than the required 10000 requests, with 0 additional effort on the external Rate API. 

## 3. Design

Client requests are answered **only from Redis** and never wait for the pricing model. A separate refresher fetches all 36 prices in **one batch call every 4 minutes**, with up to two retries (15 s, then 120 s) and a daily retry cap. That's at most 960 model calls a day, whatever the traffic. Each price expires 5 minutes after it was requested from the model. If no valid price exists, clients get a `503` with `Retry-After` instead of a stale price. A Redis lock makes sure only one refresher calls the model, even with several running.

- **[Design decisions](docs/DESIGN.md):** each problem, the options, the decision and its trade-offs (short).
- **[Notes and thought process](docs/NOTES_AND_DESIGN.md):** the full investigation and thought process, including model measurements, alternatives and reasoning.

## 4. Quick Start Guide

### Try in 1 minute:
```bash
docker compose up -d --build

# wait for the above to finish and run the below commands
curl -s -w '\n' http://localhost:3000/health
curl -s -w '\n' -H "Authorization: Bearer 52a6a629f59e8e4ab57e47386d223b9f6bc811962860e66c5bee6263542523ef" \
  'http://localhost:3000/api/v1/pricing?period=Summer&hotel=FloatingPointResort&room=SingletonRoom'
```

Here is a more detailed list of common commands for building, running, and interacting with the Dockerized environment.

### Build & Run The Main Application

- **Prerequisites:** Docker with Compose v2; ports 3000 and 8080 free.
- **First start:** Right after `up`, the refresher fills all 36 rates within a few seconds. Until then pricing returns 503. Check `/health` for `ok`.

```bash

# Build and run the Docker compose
docker compose up -d --build

```

### Testing API work

#### Available Endpoints

| Method | Path | Auth | Purpose |
|---|---|---|---|
| `GET` | `/api/v1/pricing` | `Authorization: Bearer <api key>` | The current price for one room |
| `GET` | `/health` | none | Rate availability and freshness: how many rates are valid, the oldest rate's age, retries used today |
| `GET` | `/up` | none | Liveness: the app has booted (for Docker and load balancers) |

All responses are JSON. Errors always have the shape `{"error": "..."}`.

#### Pricing API

The main API endpoint providing rates is `/api/v1/pricing`.

##### `GET /api/v1/pricing` parameters and header

All three are required and must match one of the values exactly (case-sensitive).

| Parameter | Valid values |
|---|---|
| `period` | `Summer`, `Autumn`, `Winter`, `Spring` |
| `hotel` | `FloatingPointResort`, `GitawayHotel`, `RecursionRetreat` |
| `room` | `SingletonRoom`, `BooleanTwin`, `RestfulKing` |

Requests without a valid key get `401 {"error": "Missing or invalid API key"}`.

**Review key:** `52a6a629f59e8e4ab57e47386d223b9f6bc811962860e66c5bee6263542523ef`
This key exists only for local review of this assignment and is not used anywhere else.
**Creating an API key:** To create your own key, see [D10](docs/DESIGN.md#d10-authentication-api-keys-stored-as-sha-256-digests).

Example request:
```bash
# Send a sample request to the running service
curl -H "Authorization: Bearer <your-key>" \
  'http://localhost:3000/api/v1/pricing?period=Summer&hotel=FloatingPointResort&room=SingletonRoom'
```

##### `GET /api/v1/pricing` responses

| Status | Body | Meaning |
|---|---|---|
| `200 OK` | `{"rate": 74600}` | The current price, an integer. Never older than 5 minutes. |
| `400 Bad Request` | `{"error": "Missing required parameters: period, hotel, room"}` | At least one parameter is missing or empty. |
| `400 Bad Request` | `{"error": "Invalid period. Must be one of: Summer, Autumn, Winter, Spring"}` | A value isn't in the list above (same for `hotel` and `room`). |
| `401 Unauthorized` | `{"error": "Missing or invalid API key"}` | No `Authorization: Bearer` header, or an unknown key. Checked before the parameters. |
| `503 Service Unavailable` | `{"error": "No current rate is available right now. Please retry shortly."}` | No valid price right now (the pricing model is failing or the rate store is unreachable). Comes with a `Retry-After: 20` header. |
| `404 Not Found` | `{"status": 404, "error": "Not Found"}` | Unknown path (production; development shows debug details). |
| `500 Internal Server Error` | `{"status": 500, "error": "Internal Server Error"}` | An unexpected bug. No details are exposed; the full error is in the logs, under the request id. |

Every response includes an `X-Request-Id` header. Quote it when reporting a problem: it appears in every log line for that request.

#### The refresher

`docker compose up` also starts the `refresher` container (`./bin/rails rates:refresher`).
A task that utilizes the Refresh Coordinator and Rate Refresher services to keep all prices within our valid limit.

Usable commands:

**Manual one-off refresh:**
```bash
docker compose exec interview-dev ./bin/rails runner 'p RateRefresher.new.call(timeout: 15)'
```

**See logs, restart, scaling:**
```bash
docker compose logs -f refresher             # see refresher logs (attempts, results)

docker compose restart refresher             # needed after every code change: the loop doesn't reload code

docker compose up -d --scale refresher=3     # Setup several refreshers: only a single process with the lock calls the external API
```

### Health Monitoring

#### `GET /health` endpoint

Meant for monitoring and alerts: are rates available, and how fresh are they.

```bash
# Send a sample request
curl -s -w '\n' http://localhost:3000/health
```

**Status reply information**
| Status | `status` field | Meaning |
|---|---|---|
| `200 OK` | `"ok"` | All 36 prices are valid. |
| `200 OK` | `"degraded"` | Some prices are missing or expired; the refresher is behind. Requests for those return 503. |
| `503 Service Unavailable` | `"down"`, `"error": "No rates available"` | No valid price at all: every pricing request currently gets 503. |
| `503 Service Unavailable` | `"down"`, `"error": "Rate store unavailable"` | Redis is unreachable. |

**Response Example**: `{"status":"ok","valid_rates_count":36,"expected_rates_count":36,"oldest_rate_age_seconds":169.1,"retries_used_today":9}`

`/health` exposes only counts and ages, never prices. Alert on `degraded` lasting more than 5 minutes, or on any 503.

#### `GET /up` endpoint

`200` when the app has booted, `500` if it failed to boot.
Meant for load balancers to evaluate whether the service is up or not.

```bash
# Send a sample request
curl -i http://localhost:3000/up
```
**Response Example:**

  - HTTP/1.1 200 OK - empty green HTML page when the app has booted


## 5. Developer experience

### Configuration

| Variable | Required | Purpose |
|---|---|---|
| `RATE_API_URL` | yes | External Rate API base URL |
| `RATE_API_TOKEN` | yes | External Rate API token (a secret store in production) |
| `REDIS_URL` | yes | Redis connection |
| `API_KEY_DIGESTS` | yes | Comma-separated SHA-256 digests of accepted client API keys |
| `QUOTA_TIME_ZONE` | no | Time zone of the model's daily quota reset (default: app zone, JST) |
| `RAILS_LOG_LEVEL` | no | Log level in production (default: `info`) |
| `RAILS_LOG_TO_STDOUT` | no | Development: also log to STDOUT (set for the refresher container) |
| `RAILS_MAX_THREADS` | no | Puma threads and Redis pool size (default: 5) |
| `TEST_REDIS_URL` | no | Redis for tests (default: `redis://redis:6379/15`) |
| `RAILS_ENV` / `SECRET_KEY_BASE` | production | See Production Deployment |

### Running tests

Tests need the stack running (`docker compose up -d`). They use Redis DB 15, so the app's data is untouched, and the model is never called: every HTTP call is stubbed with WebMock.

~70 tests available. Classes are small and take their dependencies as arguments, so each is tested on its own.

```bash
# Run the full test suite
docker compose exec interview-dev ./bin/rails test

# Run a specific test file
docker compose exec interview-dev ./bin/rails test test/controllers/pricing_controller_test.rb

# Run a specific test by name
docker compose exec interview-dev ./bin/rails test test/controllers/pricing_controller_test.rb -n "/stored_rate_with_all_parameters/"
```

### Running linter

```bash
# Run the linter
docker compose exec interview-dev bundle exec rubocop

# Run the linter and attempt autofix
docker compose exec interview-dev bundle exec rubocop -a
```

### Full Reset
```bash
docker compose down          # stop; the Redis volume (retry counter) is kept
docker compose down -v       # also delete Redis data: rates and today's retry counter
docker compose exec interview-dev ./bin/rails log:clear
```

### Production Deployment
The image defaults to `RAILS_ENV=development`, which shows error details on purpose. Deploy with `RAILS_ENV=production` and a `SECRET_KEY_BASE`, take secrets from a secret store, and point load balancer checks at `/up`.


## 6. Known limitations

- Redis is a single point of failure: without it, every pricing request gets 503. (Production: a replica or managed Redis.)
- If all 3 attempts in a 4-minute slot fail, clients get 503 for about 2-3 minutes until the next slot.
- The model's quota reset time zone is an assumption (`QUOTA_TIME_ZONE`).
- `json` is pinned below 3: Rails 7.1 is not compatible with json 3. Remove the pin when upgrading Rails.
- Docker and Logger timestamps are UTC, while the app's own times are JST.
- A call we gave up on (timeout) isn't cancelled at the model and would likely still count against the quota.
- SQLite/ActiveRecord came with the scaffold and are unused.
  

## 7. Possible improvements with more time

- Usage analytics, then a hybrid refresh: refresh rarely requested combinations less often, without breaking the 5-minute rule.
- A short in-memory fallback of the last valid prices for brief Redis outages.
- Per-client API keys (revocation, per-client rate limits) and request rate limiting.
- Pure JSON logs (lograge), an error tracker, metrics export and alerts.
- A command to set the retries used today by hand, after a Redis data loss.

For more details - [Notes and thought process](docs/NOTES_AND_DESIGN.md), Future improvements section


## 8. Regarding AI usage

I used an AI assistant (Claude) throughout, alongside Google and the official Rails and Redis documentation, as a pair programmer and reviewer. The direction, options and decisions were made by me, whereas AI evaluated the content, proposed additional options and challenged the plan. While I did also ask for code suggestions (especially setup conventions and language specific options) all code was directly reviewed, questioned, adapted and tested by me before it went in.

Actual tasks:
- **Investigation first and Documentation:**
  
  I explored the pricing model myself (latency, failure rate, error shapes, batch behaviour, duplicates) and wrote my analysis and options. Those notes are kept as written in `docs/NOTES_AND_DESIGN.md`. AI was brought in at a later stage, to help evaluate the approach and considerations, challenge some assumptions and finally - help condense my detailed notes into the shorter `DESIGN.md` document.

- **Design review:** I used AI to review and challenge my plan: feasibility, quota math and missed failure cases. The logic and decisions (for example do on demand requests, retry budget setting etc) were iteratively processed, narrowed down and finalised.

- **Ruby and Rails refresher:** 

  I hadn't built a Rails app from scratch in a while, so I used AI to confirm conventions and syntax, method options as well as Test setups and Minitest and WebMock patterns.

- **Refresher coordination:**

  The overall design was decided early on. The implementation details (especially the retry ladder, the daily cap, lock lifetimes and loss handling) were worked out in an iterative manner with the help of AI.
  For each raised case, the initial incorporation proposal by AI was frequently over-engineered. So all the steps were re-evaluated and reworked for simpler versions from my side.

- **Final review and debugging:** After a part of the implementation was ready, AI helped setup test mocks, review and test the code and helped trace real issues, such as a trailing comma that sent requests without a body, and the json 3 / Rails 7.1 incompatibility pulled in by RuboCop.

All 70 tests and the linter pass, and every behaviour described in this README was checked against the running app.
