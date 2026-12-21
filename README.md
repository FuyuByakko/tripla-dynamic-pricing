<div align="center">
   <img src="/img/logo.svg?raw=true" width=600 style="background-color:white;">
</div>

# Backend Engineering Take-Home Assignment: Dynamic Pricing Proxy

Welcome to the Tripla backend engineering take-home assignment\! 🧑‍💻 This exercise is designed to simulate a real-world problem you might encounter as part of our team.

⚠️ **Before you begin**, please review the main [FAQ](/README.md#frequently-asked-questions). It contains important information, **including our specific guidelines on how to submit your solution.**

## The Challenge

At Tripla, we use a dynamic pricing model for hotel rooms. Instead of static, unchanging rates, our model uses a real-time algorithm to adjust prices based on market demand and other data signals. This helps us maximize both revenue and occupancy.

Our Data and AI team built a powerful model to handle this, but its inference process is computationally expensive to run. To make this product more cost-effective, we analyzed the model's output and found that a calculated room rate remains effective for up to 5 minutes.

This insight presents a great optimization opportunity, and that's where you come in.

## Your Mission

Your mission is to build an efficient service that acts as an intermediary to our dynamic pricing model. This service will be responsible for providing rates to our users while respecting the operational constraints of the expensive model behind it.

You will start with a Ruby on Rails application that is already integrated with our dynamic pricing model. However, the current implementation fetches a new rate for every single request. Your mission is to ensure this service handles the pricing models' constraints.

## Core Requirements

1. Review the pricing model's API and its constraints. The model's docker image and documentation are hosted on dockerhub:  [tripladev/rate-api](https://hub.docker.com/r/tripladev/rate-api).

2. Ensure rate validity. A rate fetched from the pricing model is considered valid for 5 minutes. Your service must ensure that any rate it provides for a given set of parameters (`period`, `hotel`, `room`) is no older than this 5-minute window.

3. Honor throughput requirements. Your solution must be able to handle at least 10,000 requests per day from our users while using a single API token.

## How We'll Evaluate Your Work

This isn't just about getting the right answer. We're excited to see how you approach the problem. Treat this as you would a production-ready feature.

  * We'll be looking for clean, well-structured, and testable code. Feel free to add dependencies or refactor the existing scaffold as you see fit.
  * How do you decide on your approach to meeting the performance and cost requirements? Documenting your thought process is a great way to share this.
  * A reliable service anticipates failure. How does your service behave if the pricing model is slow, or returns an error? Providing descriptive error messages to the end-user is a key part of a robust API.
  * We want to see how you work around constraints and navigate an existing codebase to deliver a solution.


## Minimum Deliverables

1.  A link to your Git repository containing the complete solution.
2.  Clear instructions in the `README.md` on how to build, test, and run your service.

We highly value seeing your thought process. A great submission will also include documentation (e.g., in the `README.md`) discussing the design choices you made. Consider outlining different approaches you considered, their potential tradeoffs, and a clear rationale for why you chose your final solution.

## Development Environment Setup

The project scaffold is a minimal Ruby on Rails application with a `/api/v1/pricing` endpoint. While you're free to configure your environment as you wish, this repository is pre-configured for a Docker-based workflow that supports live reloading for your convenience.

The provided `Dockerfile` builds a container with all necessary dependencies. Your local code is mounted directly into the container, so any changes you make on your machine will be reflected immediately. Your application will need to communicate with the external pricing model, which also runs in its own Docker container.

## Quick Start Guide

Here is a list of common commands for building, running, and interacting with the Dockerized environment.

```bash

# --- 1. Build & Run The Main Application ---
# Build and run the Docker compose
docker compose up -d --build

# --- 2. Run Tests ---
# Run the full test suite
docker compose exec interview-dev ./bin/rails test

# Run a specific test file
docker compose exec interview-dev ./bin/rails test test/controllers/pricing_controller_test.rb

# Run a specific test by name
docker compose exec interview-dev ./bin/rails test test/controllers/pricing_controller_test.rb -n test_should_get_pricing_with_all_parameters
```

### Testing API work

All `/api/v1` endpoints require an API key, sent as a Bearer token.
Requests without a valid key get `401 {"error": "Missing or invalid API key"}`.

**Review key:** `52a6a629f59e8e4ab57e47386d223b9f6bc811962860e66c5bee6263542523ef`
This key exists only for local review of this assignment and is not used anywhere else.

```bash
# --- Test The Endpoint ---
# Send a sample request to your running service
curl -H "Authorization: Bearer <your-key>" \
  'http://localhost:3000/api/v1/pricing?period=Summer&hotel=FloatingPointResort&room=SingletonRoom'
```

## Design

### Authentication

**How keys are stored:** the app never stores keys, only their SHA-256 hashes, in the
`API_KEY_DIGESTS` environment variable (comma separated, see `docker-compose.yml`).
Several hashes can be active at once, so a key can be replaced without downtime.
In production, a secrets manager would provide `API_KEY_DIGESTS`.

To create a new key and its hash:

```bash
KEY=$(openssl rand -hex 32)
printf %s "$KEY" | sha256sum   # use the 64 characters, without the trailing " -"
```

### Redis

We decided to use Redis as the caching service.
As part of the setup, we are creating a connection pool. As per our assumption as to the request distribution (see NOTES_AND_DESIGN.md -> Cache Refresh Strategy -> Assumption), we could reach ~75 requests a minute, so a single connection could be fast enough. But if Redis hangs, requests queue behind each other and every user waits longer. With a pool, each request waits at most 1 second (our set timeout + redic-rb's automatic reconnect) for its 503.

We also use the redis gem (client) directly, instead of `Rails.cache` with `:redis_cache_store`. Main reasons being:

- `Rails.cache` hides Redis errors by default. A fail returns `nil`, looking exactly like a cache miss.
- The scheduled refresher we have planned needs to set a lock (`SET NX`), which is not a cache operation. This means we woudl require the raw Redis client either way.
- `Rails.cache` converts to a relative `expires_in` from the insert time, whereas we are aiming at setting "request time + 5 minutes" directly.
