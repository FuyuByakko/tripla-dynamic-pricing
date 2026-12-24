# What this document is for

This document keeps a list of thoughts, considerations, checks, as well as actual decisions made and the reasoning for them in regards to the work and implementation of the pricing service.

# Content

## Initial assessment and requirement confirmation

Based on the initial problem description from the readme, this initially seems to be a simple cache implementation problem.<br>
The core requirements established are:
* *Rate validity* - a returned rate must be no older than 5 minutes.
* *Request throughput* - at least 10,000 user requests per day.
* *API token limitation* - use only a single token for communication with the model.
* *Reliability* - handle errors, slow responses and timeouts gracefully.

#### Incoming Requests
Looking at request examples (and confirming that in the tests), we see that all incoming requests are a single combination of "period-hotel-room", and not an array of several options.
This leads me to believe that the main target of this API would be pages/apps and in general clients serving a specific room rate request (and not an aggregator type page that shows multiple different options).<br>
This is important for us to decide on how to handle multiple incoming request logic and also allowable response times.

#### Incoming request validation
A quick look at the controller setup shows that we already have parameter validation setup!
This is a critical first step to avoid random unaproved options to cause issues either in the cache or the model.
Examples:
- `{"error":"Missing required parameters: period, hotel, room"}`
- `{"error":"Invalid period. Must be one of: Summer, Autumn, Winter, Spring"}`
The status of `Bad Request` also seems apropriate

#### Response check
A quick test of the existing endpoints shows that we can get actual rates, `null` as the rate value, as well as errors such as `{"status":500,"error":"Internal Server Error","exception":"#\u003c...` with a long convoluted (and a bit too detailed) error message.

So response hadling (both successful and errors) will have to be looked at.

#### "External" Rate API (Model) checks
Looking at the documentation, the critical limiting factor is that a single API token only allows 1,000 requests per day.<br>
This shapes our goal into a more specific target picture:<br>
*Handle >10,000 daily incoming requests, while generating < 1,000 actual model calls.*

Another point of note is that the model actually takes in an ARRAY of "period-hotel-room".
Considering the required >90% reduction in request volume to the model, we will need to utilize this functionality. 

<details>
<summary>Response Examples </summary>

*Successful Response*

``` 
"rates": [
  {
    "hotel": "FloatingPointResort",
    "period": "Summer",
    "rate": 74600,
    "room": "SingletonRoom"
  },
  {
    "hotel": "GitawayHotel",
    "period": "Autumn",
    "rate": 42500,
    "room": "RestfulKing"
  }
]
```

*Error Response 1* (Status 200) - Note Success status, but error content

```
{
  "message": "Failed to process rates due to an intermittent issue.",
  "status": "error"
}
```

*Error Response 2* (Status: 500)

```
{
  "error": "An unexpected internal error occurred"
}
```

*Error Response 3 - API token limit exceeded* (Status: 429)

```
{
  "error": "Rate limit exceeded (1000/day)"
}
```

*Error Response 4 - API token not provided/wrong* (Status: 401)

```
{
  "error": "Unauthorized"
}
```
</details>

<details>
<summary>Response timing examples (Cut off at 20 seconds)</summary>

```
1 200 0.003087s
2 200 0.003302s
3 200 0.002410s
4 200 0.002360s
5 200 0.002486s
6 200 0.002690s
7 200 0.002297s
8 200 0.002379s
9 500 0.002727s
10 200 0.003522s
11 200 0.002531s
12 200 0.002540s
13 200 0.003821s
14 200 0.002166s
15 200 0.070796s
16 500 0.002713s
17 200 0.002126s
18 200 0.004552s
19 200 0.003411s
20 200 0.001982s
21 000 20.002984s
22 200 0.003133s
23 200 0.003377s
24 200 0.002328s
25 200 0.003311s
26 500 0.002423s
27 000 20.002457s
28 200 0.004033s
29 200 0.003269s
30 200 0.002861s
31 200 0.002251s
32 000 20.002539s
33 200 0.004079s
34 200 0.003732s
35 200 0.002468s
36 200 0.002853s
37 500 0.002420s
38 200 0.002366s
39 200 0.002767s
40 200 0.002342s
41 200 0.002912s
42 200 0.002456s
43 200 0.002525s
44 200 0.002931s
45 200 0.003354s
46 500 0.002361s
47 200 0.002596s
48 200 0.002559s
49 200 0.002379s
50 200 0.002504s
51 000 20.001609s
52 200 0.003224s
```
</details>
The absolute majority of requests get a response within miliseconds. Realistically, a model working with live data would take at least a couple seconds, so the considerations below will always keep that in mind.
Also managed to get a request that did not provide a response taht took 2 minutes to complete (aka potential timeout).
All the rate results have been integer, so we will assume that is always the case for the purpose of this excercise.

Tested:
- calls with a single param
  - On success: Return an array with a single element
  - Can take up to 2 minutes and still return a successfull response
  - Can result in an error

- calls with multiple params
  Same results as with a single parameter.

- call with duplicate params
  Main behaviour is same as regular requests.
  The API returns all entries, including duplicated ones separately,albeit with a price difference. At the moment the difference is primarily due to the simle implementation of the service for this task, however, actual production service could also result in similar differences, so this should be checked!

- calls with all possible permutations of the input params
  The model accepts the maximum available number of combinations (36 for us). Behaviour is same as above.

- concurrent calls
  Concurrent calls work are not blocked, and provide the same responses. At least for the purposes of this exercise - there does not seem to be any slowdown or increased error rate

> [!NOTE]
> In case of an actual production setup, I would reach out to the team responsible for the Rate API and confirm the following:
> - Realistically, what is the cost difference between running the model with 1 input, multiple inputs and maximum number of inputs. This is important both from a financial AND response time perspective.
> - Do failed requests count towards the API usage? Since the depending on where the error happens, the model might not have been invoked - so no cost incurred.
> - In expectation of future growth (new hotels, new room times), is there an actual maximum number if inputs that should be set up on our side?
> - As a general Service strenthening thought - is it expected behaviour on their side - to be able to process process duplicates within the same request, and potentially return slightly different prices for each entry.

Overall, the API seems to work primarily as documented and no extremely unexpected behaviour or visible limitations.

> [!WARNING]
> To keep note: Documentation states in the response format that rate is given as a string.
> in the dropdown examples, we can see that the actual response was a number.
> This needs to be accounted for when processing it within the app.


#### Summary

The initial requirements seem clear, but deeper checks revealed a few problems.

> [!IMPORTANT]
> We have a total of possible 36 (4 seasons x 3 hotels x 3 room types) possibilites as incoming request parameters. To refresh a single combination every 5 minutes we would need to do 288 (24h * 60m / 5m) requests the model. With 36 possible combinations, the aboslute worst case scenario is we would make over 10 thousand requests, even considering a 5 validity!
This means that the batch functionality of the model becomes critical for us to keep under the 1,000 limit.

## Initial solution considerations
* The initial idea of cache is still the correct way to go to establish a 5 minute validity period and avoid additional calls to the model.

### Cache type options
- In memory
- Quick access memory: Redis
- Persistent Storage: SQLite/Postgress

In memory cache seems like the simplest imlementation. It also extremelyfast in terms of data retrieval speed. However we face the drawbacks:
- inability to handle multiple isntances of the application (spike handling / crashes)
- No persistance of data (on crash or restart)

Persistent storage would be the slowest opton. While it solves the issue with restarts/crashes, it creates a few other issues (SQLite's coplicated sharing betwen different instances and needing a harder setup on concurrency and postgress would require a huge separate infrastructure componenent and a bunch of additional overhead).

A caching service such as Redis seems like the perfect middle ground.
- While it does not provide persistance without explicit setup, our data is valid for only 5 minutes, after which it has to be renewed. 
- It supports TTL expirations already, provides fast lookups, but unlike in memory caches, multiple instances of the app can share the data. It can also be used for refresh coordination and shared quota accounting.
- Even if the application is meant tobe run as a single isntance, this is still useful for both horizontal scaling during request peak periods and rollovers to a new service version without service dropping.

> [!TIP]
> *Decision:*
> For our particular requirements, we will proceed with Redis. An approach that prioritizes speed, stability, innate support for data expiration and ability to support multiple instances of the app should rollover, or horizontal scaling prove necessary.
> Addition: To make sure that the Refresh Coordinator still has track of the total retries even in case of a Redis instance crash, we will enable persistance.
>
> *The trade-off:*
> Redis does have the slight drawback of added complexity of introducing additional infrastructure.
> But the speed, stability and functionality (liek automatic TTL, locks) it offers are good enough to offset the problems.

### Cache Refresh Strategy

#### Assumption
Before going making the decision let us consider the expected traffic. With 10,000 daily requests, the traffic will not be ideally spread out. Considering the average person's schedule, we can more or less assume something along the lines of 30% in the morning, 45% in the evening, and the remaining 25% spread out through the day. Even spread out evenly, we calculated ~7 requests/minute, with peak hours available, the requests during quiet time could drop to 1-2 per minute or even lower.

#### Options
There are 2 main options we can consider for getting new updates - `on demand` and `scheduled prefetch`.

A per request `on-demand` approach would trigger price calculations when incoming requests encounter cache misses. However, in the initial check we have determined, that we cannot process each on demand request separately, as that would most likely put us over the 1,000 request limitation. This means that the ability to utilize the batch request functionality of the external pricing API is a must.

However, aggregating individual different combinations into a single batch requires collecting multiple incoming requests over a time window. And this introduces a trade-off:

- Short collection windows result in poorly utilized batches and potentially many individual external API calls.
- Longer collection windows improve batch utilization but introduce additional latency for users waiting for their prices.

This problem exists independently of the exact traffic distribution. Higher traffic may improve batch utilization during peak periods, but cannot guarantee efficient batching during quieter periods.

Another requirement that on-demand refreshes brings - concurrency management. Multiple requests might reach the cache at the same time, get a miss, and both requests would then trigger a request for a cache refresh. Scheduled pre-fetches largely avoid this issue (this can still be triggered by long requests, retries or parallel instances).

`Scheduled prefetch` on the other hand provides consistent data availability and freshenss for all requests, without artificial delays. We have full utilization of the batch functionality of the endpoint, as well as a predictable plan on how many requests will be made to it.
Since all incoming requests will be primarily reading from the cache, we drop the need for incoming user requests to coordinate and trigger individual cache refreshes. Instead, the application has a centralized refresh mechanism that operates independently of incoming traffic.

However we still need to prevent overlapping refresh jobs (if an external API call takes longer than the scheduling interval or multiple application instances try to schedule a refresh in the same window). This can be handled through a distributed lock or another mechanism that guarantees a single active refresh operation across application instances.

The biggest downside of this approach is that that we will be requesting and processing all combinations, including ones that are rarely or never needed. This is a point where the model runtime costs should be considered!

#### Decision

Considering that the possible parameter combination amount is relatively small(only 36), and the model tests show that it can handle a batch of all 36 without any large slowdowns or effects,for this project we decide to do the following

> [!TIP]
> *Decision:*
> Use scheduled background jobs to refresh pricing data in batches, rather than relying on incoming requests to trigger external API calls. This allows the application to take full advantage of the external API's batch functionality.
> This also makes external API consumption predictable and easier to keep within the daily quota.
>
> *The trade-off:*
> While scheduled refreshes do "empty work" by calculating prices for combinations that are rarely or never requested. It also introduces additional complexity in background-job scheduling, failure handling, and refresh coordination requirements.
> These costs are considered acceptable given the small parameter space and the benefits of predictable API usage and efficient batching. Furthermore, this provides a much better client experience, where the rates would be ready in the majority of the requests, as opposed to having to wait.

Note: the simples combination of the 2 options could be the "refresh all combinations on ANY cache miss". While this option does have the benefit of not making requests during 0 activity windows, this still keeps a lot of the drawbacks of the on demand option, like having to make sure we do not trigger concurrent requests. This also means that the first request would need to wait for results allowing for not time to handle retries etc. From user's perspective, having to wait or getting errors is always annoying, and background scheduled refreshes lower the risk of that.

### Future Considerations: Hybrid updates using actual Usage Analytics

The ideal solution would be data-driven and fine tuned to address the requests more directly.
For this we would introduce analytics to capture:
- Request frequency over time.
- Frequency of requests per hotel, period, and room type.
- Cache hit/miss rates.
- Pricing API execution time and batch size.
- Pricing API consumption and failures.

Based on such data we can establish:
- Actual time periods where scheduled batch refreshes are not obligatory<br>
  For example if we see that between 2 and 4 am we only get a handful of requests, instead of doing automatic ~24 refreshes (every 5 minutes in a 2 hour window), we can set that to be on demand
- A subset of high-demand parameters  to prioritize for scheduled background refreshes.<br>
  For example, if usage analytics show that demand is heavily concentrated around particular periods(for ex. Summer), the application could prioritize frequently requested combinations and reduce refresh frequency for rarely used ones. Similarly, during periods of low demand, refreshing only a subset of the parameter space (for example, one season's nine combinations instead of all 36) could reduce unnecessary computational cost.

As anote though, any adaptive strategy would still preserve the five-minute maximum price freshness requirement for combinations that the application serves.

## Other considerations for implementation

### Cache unavailability

If the cache fails, we can have several options to handle this:
- respond with an error about price not being available
- direct passthrough to the external rate api

Considering that rate provision is a core requirement for a hotel/booking related business, stopping such a service for an extended period of time can be detrimental to the image of the service. On the otherhand, continuing to make requests, especially during peak hours with the caching service not working, can use up the request limit in a short time frame, resulting in the inability to use the service as a whole for the rest of the day. 

> [!TIP]
> *Decision:*
> For this reason the main option considered right now would be to:
> - Not call the model directly
> - Return a service error response
> - Alert on cache failure and refresh health
>
> *The trade-off:*
> A full day outage due to rate limiting is a much bigger problem than several minutes of service outage. Adding a backup caching system would create a lot of additional moving parts and complexity, with an additional batch of requirements. 
>
> *Future option:*
> Create said backup internal memory cache which would be used by the individual Puma processes would keep their own version of the cache for the incident period. This would still incur additional costs, but would prevent down time and the said costs would be fairly limited.

### Cache expiration and refresh cadency

At the moment our requirements state that the rate is valid for 5 minutes.
Realistically speaking, the model would need some time to run (potentially several seconds), including transfer time, etc - we would have slightly under 5 minutes of actual validity.
If we get a slow response that takes 40 seconds (for whatever reason), theoretically the rate could be accurate for only the remaining 4 minutes 20 seconds. 
Ideally, we should start the 5 minute validity window from the moment of the outgoing request to the external rate API (model) is made.
Furthermore, as we have confirmed, we can get slow and error responses.

> [!TIP]
> *Decision:*
> While keeping the TTL setting of 5 minutes (starting from the outgoing request timestamp). The scheduled refresh cadence will be set for a 4m. This way we should not incur a gap where the old rate is no longer valid, but the new rate is still not obtained from the model.
> Additionally, this provides us with time to cover for both a potential retry and account the occasional delays in responses.
>
> *The trade-off:*
> With a schedule of every 5 minutes, we would be doing a total of 288 batch requests per day (not accounting for retries). With a decreased window of `every 4 minutes` the number of batch requests increaases to 360. This is a very acceptable number, still well within our boundaries!

### Timeouts, retries and quota
The longest delay measured so far was ~2 minutes. Waiting for the maximum period with each request would make it problematic to ensure a clean refresh timing.<br>
While somewhat arbitrary, with some testing, we can determine the usual response time of the external rate API. For the purposes of this exercise we are considering 15 seconds to be realistic for a start.


> [!TIP]
> *Decision:*
> - Original scheduled call with a 15s read timeout.
> - Retry attempt 1: 15s read timeout, so a successful reply lands before the previous rates expire. Current rates are still valid to handle incoming requests.
> - Retry attempt 2 (only if 1 fails): 2 minute timeout, to allow for a slow but working model.Since we do get late replies, a late reply would be better than no reply for the full 4 minutes.
> If both retries fail, wait for the next scheduled refresh. Expired rates are never served.
> Retries are capped at 600 per day. With 360 scheduled calls the maximum is 960, under the 1,000 limit even if the model is down all day.
> In the future, the actual timeouts can be adjusted based on commincaitions with the AI team and real analytial data.
>
> *The trade-off:*
> If both attempts fail, clients get no price for up to ~3 minutes, in exchange for never risking the daily quota.

### Access to this API service

The external rate API is protected by a API key, and potentially could also be protected by security rules if deployed within the same cloud instance as this application.
However, based on the requests, this application itself could be servicing multiple different public clients. Meaning the current setup of "anyone can access and call the service" is also a hazard.
Ideally we could setup client ID whitelists, or additional protective infrastructure.
The assumption we are making here is that the callers of this service are apps or services that can set an API token securely.

> [!TIP]
> *Decision:*
> For this task we set up a simple API key check: clients send `Authorization: Bearer <key>`, and requests without a valid key get a 401.
> Only SHA-256 hashes of the keys are stored, in an environment variable that a secrets manager would fill in production. It accepts several keys, so the old and new key can work during a change.
>
>*The trade-off:*
> Changing a key needs a restart, and this only suits server-to-server clients, since a key inside a public web page is not secret. A database table with per-client keys is listed under future improvements.

### Scheduler setup
Requirement: runs every 4 minutes and once on start, independent of web traffic, failures visible, little custom code.
- Thread inside Puma: Requires no extra process. However, it runs per worker, dies with the web app and can stop unnoticed.
- Sidekiq + sidekiq-cron: A very standard options for Rails. Comes with ready dashboard job history and the jobs are easy to add. Downside of two new gems and one extra process to monitor.
- Own loop process in a separate scheduler: No new dependencies and short code setup. However, since this is a custom solution, would require writing custom scheduling, shutdown and error handling.
- Other options (for ex. Solid Queue): can be Rails-native, however in the example, Solid Queue needs a database-backed queue setup.

*Duplicate runs:* every option can end up running in several places (instances, Puma workers, deploys). Before each model call, the refresh job takes a short Redis `SET NX` lock, so only one attempt runs at a time. Redis also stores how many attempts the current 4-minute slot has had and whether it is done. This keeps us safe regardless of the scheduler.


> [!TIP]
> *Decision:*
> Our own loop, in a separate `refresher` container using the same image as the web app.
> This creates exactly one job, with its own retry rules and daily cap. Sidekiq's main features would go unused, as its automatic retries don't follow our timing or daily cap. Only needs Redis, which we already use.
> A Redis lock allows only one attempt at a time, across all running instances.
> Each pass of the loop makes one attempt. If it fails, the next pass tries again, up to 3 attempts per slot.
> If the process is killed, the lock expires by itself and the remaining attempts continue, from the restarted process or another instance.
>
> *The trade-off:*
> - One more process to monitor, with no ready-made dashboard. We log every refresh and need an alert on rate age.
> - If the refresher process is killed mid-refresh, Docker restarts it, and we need to wait for the next slot for a refresh.
> - If the Redis instance dies, the Refresh limit would get lost without persistance. We accept this for the time being, as we would still  
>
> *When to reconsider:*
> If we add more background jobs, such as analytics or the hybrid refresh, we move to Sidekiq.

## Summary of confirmations to other teams:

For the AI & Data Science team:
- actual runtime costs of the external rate api (model):
  - duration and computation cost comparison for running the model with 1 input, multiple inputs, max input (36 for our current case).
  - actual maximum limitations if any
- do failed requests counts towards the API usage
- Does the API cancel processing when the client disconnects or times out?
- Do we have options where we receive rates wwith decimal values?
- What time does the Token actually reset? (UTC/JST ?). Ideally we would want to match ur retry budget to the same reset timing.

To the consumers of our service:
- do we have any initial statistics about request distributions by time, parameters, clients etc?
- what kind of clients (apps, browsers, etc) are going to calling our service?

## Future improvements:

- Improved analytics:
  Initial "analytics" are setup as just a simple logs of the parameters, whether cache was hit or not (which should be true in most cases for our implementation), request time and remaining validity.
  This should a bit more analyzable by using specialized tools (Honeycomb or other BI tools if source processed as proper data source)

- Implementation of the hybrid refresh strategy based on analytics.
  The importance of this point rises depending on the AI team's replies on the model runtime and computation costs and their dependency on input parameters.
  Having a more specific refresh cadency, where we only obtain the required amount of data on a scheduled refresh cycle, and then only have a few additional requests with the outliers  based on actual data should lower the overall costs from the service as a whole (lower computational costs, even if the number of requests does not changeor increase slightly).

  To note: in case of this hybrid strategy, we are NOT talking about permitting individual param requests (aka a single request for a single combination of period:hotel:room). We should still utilize a batched request version, unless analytics prove that we are not getting any benefits from it.

- Backup in-memory cache for all entries to cover Redis outage

- Setup rate limiting to the service to prevent request floods

- Expand API key setup - per-client keys (potentially in a database with names), revocation and per-client rate limits. Support for secure direct browser requests (JWT Tokens etc) if such a need is determined.

- Update the rate service and validations to support decimal rates if such a need arises.

- Consider persisting Coordinator results (daily retry budgets used, running day's budget in case Redis fails).
  This is also useful in case the Redis volume dies, and we loose the active daily retry count.
  For such asituation an additional one-off command could be built, taking in the number of retries used, and using a method on the Refresh Coordinator to update the values.  
