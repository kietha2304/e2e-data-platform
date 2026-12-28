# Merchant insights

What a seller on the marketplace opens to see how their shop is doing: a
dashboard, the API behind it, and a load test that measures how many queries
per second the stack sustains and at what latency.

The API reads the serving tables (`lakehouse.serving`, built by dbt) through
StarRocks over the MySQL protocol. The browser never talks to the engine.

```
internal/            the internal page and its API, see below
app/web.py           what the two APIs share: timing header, JSON, /healthz
app/main.py          the API: endpoints and validation
app/queries.py       every SQL statement the app sends: one table each, no joins
app/status.py        what is kept in memory: each market's dates and each shop's market
app/payloads.py      rows to JSON
app/engine.py        connection pool and timed query
app/config.py        configuration from the environment
app/static/          the pages: home.html at /, index.html and app.js for sellers, buyer.html and
                     buyer.js for buyers; common.js and app.css are shared with the internal page
loadtest/            the load test (python -m loadtest)
dev/                 the stand-in tables for development
```

## The internal page

For the marketplace's own teams, at `/internal/` of the same service. It reads
`lakehouse.marts` with a StarRocks user of its own.

```
internal/cards.py    one card, one mart, one fixed statement
internal/main.py     under /internal: GET /api/cards/{key}?market=&months=1|3|6|12, /api/built/{tab}, /api/status
internal/static/     the page; it also loads app/static/common.js and app.css
```

To add a card, add its statement to `CARDS`, then a render function and an entry
in `TABS` in `internal.js`. A statement returns sums; the page works out the
rates, so that they stay right over several months or markets.

## There is no login

This is a demo. The dashboard's shop picker ("Log in as") stands in for
signing in, and anyone who can reach the page can open any shop. In a real
seller centre the shop would come from the session, not from the address.

## Configuration

| Variable | Default | |
|---|---|---|
| `INSIGHTS_ENGINE_HOST` | `starrocks` | the engine's host |
| `INSIGHTS_ENGINE_PORT` | `9030` | its MySQL-protocol port |
| `INSIGHTS_ENGINE_USER` | `insights_external` | a read-only user (`STARROCKS_EXTERNAL_USER`) |
| `INSIGHTS_ENGINE_PASSWORD` | empty | its password (`STARROCKS_EXTERNAL_PASSWORD`) |
| `INSIGHTS_TABLES` | `lakehouse.serving` | where the tables are: `catalog.namespace`, or a database |
| `INSIGHTS_POOL_SIZE` | `10` | most connections to the engine, per worker process |
| `INSIGHTS_QUERY_TIMEOUT_SECONDS` | `15` | the engine gives up on a query after this |
| `INSIGHTS_PLANNING_TIMEOUT_SECONDS` | `3` | and on planning one after this |
| `INSIGHTS_INTERNAL_ENGINE_USER`, `…_ENGINE_PASSWORD` | `insights_internal`, empty | the internal page's user (`STARROCKS_INTERNAL_USER`) |
| `INSIGHTS_INTERNAL_TABLES` | `lakehouse.marts` | where its tables are |
| `INSIGHTS_INTERNAL_POOL_SIZE` | `3` | its most connections, per worker process |
| `INSIGHTS_INTERNAL_PLANNING_TIMEOUT_SECONDS` | `10` | its limit on planning a query |
| `WEB_CONCURRENCY` | `1` | worker processes (read by uvicorn itself) |

The API listens on port 8000. `GET /healthz` answers 200 when the engine
answers `SELECT 1` within three seconds and 503 when it does not.

```
docker build -t edp/insights apps/insights
```

## The API

Every endpoint is a `GET`, is about one shop or one buyer named in the path,
and runs one fixed statement on one table. Nothing accepts SQL, table names
or filters.

No statement joins. Each worker process reads what "today" is in each market,
and where the data starts, from `shop_overview` once a minute, and asks for a
shop's market once, the first time the shop is asked about. After that a
question about a period is one statement with the shop id and literal dates.
Interactive documentation is at `/docs`.

| Endpoint | Parameters |
|---|---|
| `/api/shops` | `q` (part of a name or id, at most 80 characters), `limit` 1-50 |
| `/api/shops/{shop_id}/overview` | |
| `/api/shops/{shop_id}/sales` | period |
| `/api/shops/{shop_id}/products` | period, `limit` 1-50 |
| `/api/shops/{shop_id}/traffic` | period |
| `/api/shops/{shop_id}/ads` | period |
| `/api/shops/{shop_id}/operations` | period |
| `/api/shops/{shop_id}/wallet` | period |
| `/api/shops/{shop_id}/stock-alerts` | `limit` 1-100 |
| `/api/shops/{shop_id}/ratings` | `limit` 1-50 |
| `/api/buyers/{user_id}/overview` | |
| `/api/buyers/{user_id}/monthly-spend` | `months` 1-36 |
| `/api/buyers/{user_id}/categories` | `limit` 1-50 |

A period is either `days=N` (1 to 366, default 7) or `start=` and `end=`
(dates, at most 366 days apart). "Today" is the `as_of_date` of the shop's
market, not the clock: `days=30` is the 30 days up to it, and a period never
runs past it. A change against the period before is null when that period
starts before the market's `data_start_date`.

Rates and changes are fractions (0.25 is 25%) and null when there is nothing
to divide by. They are worked out from counts, never read from the tables'
daily rate columns. Unknown ids answer 404, bad parameters 422, and an engine
that cannot be reached 503.

Each answer carries `Server-Timing: engine;dur=…, total;dur=…` in
milliseconds: the query in the engine, and the whole request in the API. The
dashboard's footer shows both for every query the page made.

## Load test

It runs inside the app's image. `sql` sends the dashboard's statements
straight to the engine; `http` calls the API. Both simulate users who open
the dashboard of one shop after another (the nine questions of all its tabs, each sent
as soon as the last is answered) and pick shops from `shop_overview`, busier
shops more often. `sql` sends what the API sends once it is warm: it reads
each shop's as-of date before the clock starts. In `http` mode
the API's first question about a shop costs one extra small statement.

```
set -a; . ./.env; set +a
export INSIGHTS_ENGINE_USER="$STARROCKS_EXTERNAL_USER" INSIGHTS_ENGINE_PASSWORD="$STARROCKS_EXTERNAL_PASSWORD"
mkdir -p apps/insights/loadtest/results

# sql: straight to the engine
docker run --rm --network edp_default \
  -e INSIGHTS_ENGINE_HOST=starrocks -e INSIGHTS_ENGINE_USER -e INSIGHTS_ENGINE_PASSWORD \
  -e INSIGHTS_TABLES=lakehouse.serving \
  -v "$PWD/apps/insights/loadtest/results:/results" \
  edp/insights python -m loadtest --mode sql --output /results/sql.json

# http: through the API (here a service called insights)
docker run --rm --network edp_default \
  -e INSIGHTS_ENGINE_HOST=starrocks -e INSIGHTS_ENGINE_USER -e INSIGHTS_ENGINE_PASSWORD \
  -e INSIGHTS_TABLES=lakehouse.serving \
  -v "$PWD/apps/insights/loadtest/results:/results" \
  edp/insights python -m loadtest --mode http --api-url http://insights:8000 --output /results/http.json
```

Options: `--levels 1,10,25,50,100` (simultaneous users), `--duration 30`
(seconds measured per level), `--warmup 5`, `--processes` (client processes,
default half the cores), `--shops weighted|uniform`, `--seed`.

Reading the output, one row per level:

- `qps`: answers per second over the measured time.
- `p50`, `p95`, `p99`, `max`: milliseconds from just before a query is sent
  until its whole answer has been read.
- `engine p50` (http only): the part of a request the API spent waiting for
  the engine. The difference from `p50` is the API and the network.
- `errors`: queries that failed. They are not in the latencies.
- `client CPU`: the busiest load-test process, as a share of the one core it
  can use. At 85% or more the row is marked `*`: the load generator was
  probably the limit, so run again with more `--processes`.

A second table gives the same per question. The JSON file has everything.

Throughput stops rising at the level where the engine (or the API) is
saturated; from there, more users only add latency. In `http` mode the API
holds `INSIGHTS_POOL_SIZE` x `WEB_CONCURRENCY` connections to the engine;
users beyond that wait inside the API, which shows as `p50` well above
`engine p50`. On one laptop the load generator, the API and the engine share
the same cores, so the numbers describe that laptop.

## Development stand-in

`dev/create_stand_in.py` creates the database `insights_dev` in StarRocks's
own catalog, with the contract's tables and generated data (600 shops in six
markets, 120 days, 4,000 buyers), and lets the app's user read it. The three
western markets are one day behind the others, as they are for an hour a
day, so "today" differs by market. It takes
about three minutes and replaces what is there.

```
docker run --rm --network edp_default -e INSIGHTS_ENGINE_HOST=starrocks \
  -e STARROCKS_ROOT_PASSWORD -e STARROCKS_EXTERNAL_USER \
  edp/insights python -m dev.create_stand_in
```

Run the app or the load test with `INSIGHTS_TABLES=insights_dev` to use it.

## What it deliberately does not do

- No login, sessions or per-shop access control (see above).
- No writes: the engine user is read-only and every statement is a SELECT.
- No caching of answers, in the API or the browser: every page load asks
  the engine, which is what the load test is there to measure.
- No build step, bundler or framework for the page. Chart.js comes from a
  CDN, pinned and checked by hash; without it the charts show as tables.
- No page for buyers: the buyer endpoints exist, the dashboard is the
  seller's.
- No unique visitors: the tables count visitors per product and per day, so
  the funnel shows visits and says so.
