# E2E Data Platform

An open lakehouse that runs on one machine with Docker Compose. It ingests the operational database of a simulated online marketplace by incremental batch and by change data capture, builds bronze, silver, gold, marts and serving layers as Iceberg tables, and serves two kinds of reader from the same tables:

- **The marketplace company's own people**, who query everything through Spark: analysts in a SQL client, and dbt, which builds the models.
- **The marketplace's sellers**, who open a dashboard of their own shop. It is answered by ClickHouse, an engine built for many short queries, reading the same Iceberg tables.

The source is modelled on Shopee and Lazada: about 6,000 shops selling to 400,000 users in six South-East Asian countries, with checkouts split into one order per shop, cash on delivery, escrow and seller wallets, vouchers and coins, mega-sale days, sellers' advertising, parcels scanned on their way, returns and disputes. A year of history is generated on first start: 36 million rows in 58 tables.

**Contents:** [Architecture](#architecture) · [The data](#the-data) · [Requirements](#requirements) · [Quick start](#quick-start) · [Starting everything again](#starting-everything-again) · [The merchant dashboard](#the-merchant-dashboard) · [Querying](#querying) · [Monitoring](#monitoring) · [Pipelines](#pipelines) · [Ingestion](#ingestion) · [Operations](#operations) · [Current state and known gaps](#current-state-and-known-gaps) · [Security](#security) · [Repository layout](#repository-layout)

## Architecture

### Two ways in, one copy of the data

```
 Merchants, buyers ──► insights app ──► ClickHouse ─┐
                                                    ├──► Polaris ──► Iceberg on RustFS
 Analysts, dbt ──────► Kyuubi ────────► Spark ──────┘
 Airflow ─────────────────────────────► Spark jobs: ingestion, silver, maintenance
```

There is one copy of every table, in Iceberg on RustFS, and one catalog, Polaris, that says where each table is and who may read it. Two engines read it:

- **Spark**, through the SQL endpoint Kyuubi, for the platform's own work and its people: the ingestion jobs, dbt's models, and any query an analyst writes. It can read and write everything.
- **ClickHouse**, for applications: many small queries at once, each about one shop or one buyer. It stores no data, and the user the insights app logs in as can only read the `serving` tables. The insights app sends it a fixed set of questions; a seller's browser only ever talks to the app.

### Data flow

```
        traffic   stands in for the application, writes every 60 seconds
           │
           ▼
 ┌───────────────────┐
 │   postgres-prod   │   SOURCE   the marketplace's operational database, 58 tables
 └────┬─────────┬────┘
      │         │   write-ahead log: every insert, update and delete
      │         ▼
      │    ┌──────────┐      ┌─────────┐
      │    │ Debezium │─────►│  Kafka  │   CDC   12 tables, one topic each
      │    └──────────┘      └────┬────┘
      │  BATCH   46 tables        │                               dbt, SQL clients
      │  JDBC: rows changed       │  change events that arrived          │
      │  since the last run       │  since the last run                  │  SQL (JDBC)
      ▼                           ▼                                      ▼
 ┌─ COMPUTE ────────────────────────────────────────────────────────────────────────┐
 │  Spark cluster (spark-master, spark-worker). It runs:                            │
 │                                                                                  │
 │  Spark jobs   batch ingest, CDC ingest, silver build, table maintenance          │
 │  Kyuubi       SQL endpoint (JDBC): the models of dbt, the queries of SQL clients │
 │                                                                                  │
 └────────────────────────────────────────┬─────────────────────────────────────────┘
                                          │  reads and writes tables
                                          ▼
 ┌─ LAKEHOUSE ──────────────────────────────────────────────────────────────────────┐
 │  Iceberg tables in five layers                                                   │
 │                                                                                  │
 │             Spark                   dbt                   dbt                    │
 │  BRONZE ─────────────►  SILVER ─────────────►  GOLD ─────────────►  MARTS        │
 │  58 tables              58 tables              57 tables    │       51 tables    │
 │                                                             │ dbt                │
 │                                                             └────►  SERVING      │
 │                                                                     12 tables    │
 │                                                                                  │
 │  Polaris   catalog: finds each table, controls access, issues storage keys       │
 │  RustFS    object storage (S3 API): the tables' data and metadata files          │
 └────────────────────────────────────────┬─────────────────────────────────────────┘
                                          │                       merchants, buyers
                                          │  reads gold, marts, serving       │
                                          ▼                                   ▼
 ┌─ SERVING ────────────────────────────────────────────────────────────────────────┐
 │  ClickHouse     SQL engine for applications. It stores nothing: it queries the   │
 │                 Iceberg tables through Polaris                                   │
 │  Insights app   the merchant dashboard and its API: a fixed set of questions,    │
 │                 one shop at a time                                               │
 └──────────────────────────────────────────────────────────────────────────────────┘

 ┌─ ORCHESTRATION ───────────────────────┐ ┌─ PLATFORM STATE ─────────────────────┐
 │  Airflow                              │ │  postgres-meta                       │
 │  schedules and runs every pipeline    │ │  databases of Polaris and Airflow    │
 │  above                                │ │                                      │
 └───────────────────────────────────────┘ └──────────────────────────────────────┘
```

Each source table takes one of two routes into the lakehouse, chosen per table in [ingestion/sources.yml](ingestion/sources.yml):

- **Batch** (46 tables). A Spark job reads the rows changed since its last run straight from the source database. Nine small reference tables are reloaded in full each time.
- **CDC** (12 tables: orders, order lines, their status history, checkouts, payments, refunds, parcels, returns and their lines, carts and cart lines, stock levels). Debezium publishes every change to Kafka as it happens, and a Spark job loads what has arrived. The rows a table already holds are not sent through Kafka: the first run reads them straight from the source, in parallel.

From bronze onwards both routes are the same.

| Layer | Namespace | Built by | Contents |
|---|---|---|---|
| Bronze | `bronze` | Spark | Raw and append-only. Batch tables hold each row version once. CDC tables (`*_cdc`) hold the raw change events. 58 tables. |
| Silver | `silver` | Spark | One row per primary key, typed, with the source's descriptions. Rows deleted at the source are kept with `_is_deleted = true`. 58 tables, named `marketplace_<table>`. |
| Gold | `gold` | dbt | The shared dimensional model: 20 dimensions and 37 facts. |
| Marts | `marts` | dbt | 51 datasets for the marketplace's own teams: 14 rebuilt with gold through the day, 37 every night. |
| Serving | `serving` | dbt | 12 tables shaped for the merchant dashboard, one shop or buyer at a time, sorted by shop or user. |

### How a refresh runs

```
   twice an hour, at :25 and :55              every hour
 ┌─ ingest_marketplace_cdc ───────────┐     ┌─ ingest_marketplace_batch ─────────┐
 │  connector   Debezium is capturing │     │  bronze      source → bronze       │
 │  bronze      Kafka → bronze        │     │  silver      bronze → silver       │
 │  silver      bronze → silver       │     │                                    │
 └──────────────────┬─────────────────┘     └──────────────────┬─────────────────┘
                    │  leaves its changes                      │  every two hours, if silver
                    │  for the batch load                      │  has changed since the last
                    └─────────────────────┬────────────────────┘  gold build or a new day began
                                          ▼
                  ┌─ transform_gold ───────────────────────────────┐
                  │  dbt_build        builds and tests gold, the   │
                  │                   marts for the day and the    │
                  │                   serving tables               │
                  │  gold_refreshed   notes that they are fresh    │
                  └────────────────────────────────────────────────┘

   every night, 20:00 UTC                     every night, 02:00 UTC
 ┌─ transform_marts_daily ────────────┐     ┌─ maintain_lakehouse ───────────────┐
 │  dbt   builds and tests the marts  │     │  maintain_tables                   │
 │        tagged daily                │     │  compacts small files, expires old │
 │                                    │     │  snapshots, removes orphan files   │
 └────────────────────────────────────┘     └────────────────────────────────────┘

   The pool `spark` has five slots. A nightly mart takes one; dbt_build and every
   Spark job take all five, so that they never overlap.
```

Airflow has five DAGs. The two ingestion DAGs run on a clock. `transform_gold` starts after a batch load, at most every two hours, and only if silver has changed since the last gold build or a new day has begun (midnight at UTC+7); the log of the batch load's `silver` task gives the reason either way. On a new install it starts as soon as every table has been loaded once. `transform_marts_daily` and `maintain_lakehouse` run once a night. Schedules and timings are under [Pipelines](#pipelines).

### Services

The core always runs. The other groups are optional and are chosen by `COMPOSE_PROFILES` in `.env`; the default is `airflow,cdc,clickhouse`. A service listed under two groups starts with either. With `clickhouse` alone the dashboard runs without the pipelines: `make up-dashboard` does that. The definitions are in [compose/](compose/), one file per area: `storage.yml`, `lakehouse.yml`, `streaming.yml`, `airflow.yml` and `serving.yml`.

| Group | Service | On `localhost` | Memory limit | Keeps its data in |
|---|---|---|---|---|
| Core | `postgres-meta` | 5433 | 512 MB | Volume `postgres-meta-data` |
| | `rustfs` | 9000 (S3 API), 9001 (console) | 512 MB | Volume `rustfs-data` |
| | `polaris` | 8181 | 768 MB | `postgres-meta` |
| `source`, `airflow`, `cdc`, `traffic` | `postgres-prod` | 5434 | 2 GB | Volume `postgres-prod-data` |
| `spark`, `airflow` | `spark-master` | 8085 (UI) | 512 MB | Nothing |
| | `spark-worker` | 8086 (UI) | 2.5 GB | Nothing |
| | `kyuubi` | 10000 (JDBC), 4040 (Spark UI) | 2.5 GB | Nothing |
| `cdc` | `kafka` | 29092 | 768 MB | Volume `kafka-data` |
| | `kafka-connect` | 8083 | 1 GB | Kafka |
| `airflow` | `airflow-apiserver` | 8080 (UI) | 1.25 GB | `postgres-meta` |
| | `airflow-scheduler` | | 3.5 GB | `postgres-meta`, and the volumes `airflow-logs`, `dbt-state` and `spark-checkpoints` |
| | `airflow-dag-processor` | | 768 MB | `postgres-meta` |
| `clickhouse` | `clickhouse` | 8123 (SQL over HTTP) | 3 GB | Volume `clickhouse-data`: its users, the catalog definition, the views of the text-to-sql agent and its traces, no lakehouse data |
| | `insights` | 8090 (all insights pages) | 512 MB | Nothing |
| `traffic` | `traffic` | | 64 MB | Nothing |

The memory limits add up to more than Docker has: each one stops a single service from growing without bound, and none of them protects the total. See **Memory** under [Operations](#operations).

### What each component does

"Runs as" gives the Compose service names, which are the names to use with `make logs s=<service>` and `docker compose`.

| Component | Version | Runs as | What it does here |
|---|---|---|---|
| PostgreSQL (source) | 18 | `postgres-prod`, `traffic` | The marketplace's operational database, which the platform ingests. Logical replication is switched on so that Debezium can read its change log. `traffic` stands in for the application and writes to it every 60 seconds. |
| Debezium | 3.7.1 | `kafka-connect` | Reads the source's write-ahead log and publishes every insert, update and delete on the CDC tables to Kafka, one topic per table. It is a connector inside a Kafka Connect worker. |
| Apache Kafka | 4.2.2 | `kafka` | Keeps the change events until the CDC job loads them. One broker. |
| Apache Spark | 4.1.4 | `spark-master`, `spark-worker` | The processing engine of the platform. The master hands out work and the worker runs it. It runs the ingestion, silver and maintenance jobs that Airflow submits, and every query that arrives through Kyuubi. |
| Apache Kyuubi | 1.12.0 | `kyuubi` | The SQL endpoint for people and for dbt (JDBC, `localhost:10000`). It runs their queries on Spark, and lets SQL clients browse the lakehouse tables. |
| Apache Iceberg | 1.12.0 | a library inside Spark; ClickHouse reads the format itself | The table format. A table is a set of Parquet data files plus metadata that records every snapshot of it. That is what gives the lakehouse transactions, `MERGE`, schema changes and time travel, and lets two engines read the same tables. |
| Apache Polaris | 1.9.0 | `polaris` | The Iceberg REST catalog. It records which tables exist and where each one's current metadata is, decides who may read or write what, and hands engines short-lived storage credentials. |
| RustFS | 1.0.6 | `rustfs` | Object storage with an S3 API. It holds every lakehouse file, data and metadata, in the bucket `lakehouse`. |
| dbt | core 1.12.7, spark 1.11.1 | inside Airflow tasks | Builds the gold, marts and serving tables from silver as SQL models, and tests them. It sends its SQL through Kyuubi. |
| Cosmos | 1.16.0 | inside Airflow | Turns the nightly marts of the dbt project into Airflow tasks, one per mart, which builds it and runs its tests. Gold does not use it: one dbt process builds all of it. |
| Apache Airflow | 3.4.0 | `airflow-apiserver`, `airflow-scheduler`, `airflow-dag-processor` | Orchestration. The scheduler starts the DAG runs and runs their tasks itself, so Spark drivers and dbt run in its container. The API server serves the UI. The DAG processor reads the DAG files. |
| ClickHouse | 26.12.11 | `clickhouse` | The engine for applications. It reads the `gold`, `marts` and `serving` tables through its database `lakehouse`, which is the Polaris catalog, and runs the queries itself, in parallel and with caches. It stores no copy of the lakehouse; its database `internal_mcp` holds the views the text-to-sql agent reads. |
| Insights app | this repository | `insights` | The merchant dashboard and the API behind it, in Python ([apps/insights](apps/insights)). It asks ClickHouse a fixed set of questions about one shop at a time. |
| PostgreSQL (metadata) | 18 | `postgres-meta` | The platform's own state, in two databases: `polaris` and `airflow`. It holds no business data. |

Five more containers run at every start, do one setup task and exit:

| Container | Sets up |
|---|---|
| `rustfs-setup` | The `lakehouse` bucket in RustFS |
| `polaris-bootstrap` | Polaris's realm and root account |
| `polaris-setup` | The catalog; its namespaces (`bronze`, `silver`, `gold`, `marts`, `serving`, `default`); the roles; and two service accounts: `svc_engine` (Spark and dbt, read and write) and `svc_serving` (ClickHouse, read only, `gold`, `marts` and `serving` only; of the other namespaces it sees the names of the tables) |
| `airflow-init` | Airflow's database, the admin user and the `spark` pool |
| `clickhouse-setup` | ClickHouse's databases `lakehouse` (the Polaris catalog) and `internal_mcp` (views), and four users: `insights_external`, which reads `serving` and which the insights app logs in as; `insights_internal`, which reads `gold`, `marts` and `internal_mcp` and which its internal page logs in as; `internal_mcp_writer`, which the dbt project of the text-to-sql agent builds the views in `internal_mcp` with; and `internal_mcp_reader`, which that agent's MCP server logs in as and which reads only `internal_mcp` |

## The data

### The marketplace

The source database is generated on first start by the scripts in [postgres/prod/init](postgres/prod/init): the schema in `01-schema.sql`, where every table and column is described in a `COMMENT`, and the data by `02-seed.sh` and the SQL files in `sql/`. It covers the 365 days up to the moment it runs; accounts and shops go back up to three years.

| Area | Tables | What they model |
|---|---|---|
| Markets and settings | `markets`, `exchange_rates`, `categories`, `brands`, `logistics_channels`, `payment_methods`, `commission_rates`, `fulfilment_centres`, `platform_campaigns` | Six country sites, each with its currency, carriers, payment methods and VAT; daily rates to the US dollar; a three-level category tree; commission by market, category and kind of shop; the marketplace's sale events |
| Accounts | `users`, `user_addresses`, `shops`, `shop_staff`, `shop_status_history`, `shop_follows` | One account can buy and can own a shop. Shops are standard, preferred or mall, local or cross-border, and go through review, verification, holidays, suspension and closure |
| Catalogue | `products`, `product_variants`, `product_price_history`, `product_status_history` | A product belongs to a shop and is sold as variants (colour, size), each with its own price and stock. Listings are reviewed, delisted or banned |
| Inventory | `inventory_levels`, `inventory_movements` | Stock held by the seller or in the marketplace's fulfilment centres, and its ledger |
| Promotions | `campaign_products`, `shop_promotions`, `shop_promotion_items`, `vouchers`, `voucher_claims`, `order_vouchers`, `coin_transactions` | Products enrolled in double-day sales (9.9, 11.11, 12.12) and paydays; sellers' own discounts and bundles; platform, shop and free-shipping vouchers; loyalty coins |
| Advertising | `ad_campaigns`, `ads`, `ad_keywords`, `ad_clicks`, `ad_daily_stats`, `ad_credit_transactions` | Search ads bidding on keywords and discovery ads, paid per click from prepaid credit; results per ad and day |
| Affiliates and live | `affiliates`, `affiliate_conversions`, `live_sessions` | Creators earning commission on orders from their links; live-stream selling |
| Selling | `carts`, `cart_items`, `checkouts`, `orders`, `order_items`, `order_status_history`, `payments`, `refunds`, `product_daily_traffic` | One checkout across several shops becomes one order per shop. Orders go from unpaid to to-ship, shipped, delivered and completed, or are cancelled. Traffic per product and day |
| Fulfilment | `shipments`, `shipment_tracking_events`, `returns`, `return_items` | One parcel per shipped order with its scans; refused cash-on-delivery parcels; return requests and disputes |
| Money | `order_settlements`, `shop_wallet_transactions`, `shop_withdrawals` | Escrow: the buyer's money is held until the order completes, then the seller's wallet is credited with what is left after commission, fees, shipping and the discounts the seller paid for |
| Trust and service | `product_reviews`, `chat_conversations`, `support_tickets`, `shop_penalty_points`, `search_keyword_daily` | Ratings with seller replies, buyer-to-seller chats with response times, tickets, penalty points, what buyers search for |

Page views, searches and ad impressions are not stored one by one: a real marketplace keeps those in an event stream. They appear as the daily counts a tracking service would publish (`product_daily_traffic`, `ad_daily_stats`, `search_keyword_daily`).

**Size.** `SEED_SCALE` in `.env` sets it, and is read only when the `postgres-prod` volume is created. At `1`: 5,992 shops, 400,000 users, 178,000 products with 410,000 variants, 1.0 million checkouts making 1.31 million orders and 2.37 million order lines, 5.8 million status changes, 5.3 million parcel scans, 2.3 million ad clicks; 35.7 million rows in all, generated in about 4 minutes. At `0.05`: about 1.9 million rows in about 10 seconds.

| Market | Currency | Share of users and orders | Orders paid on delivery |
|---|---|---|---|
| Indonesia (ID) | IDR | 34% | 36% |
| Vietnam (VN) | VND | 20% | 55% |
| Thailand (TH) | THB | 15% | 40% |
| Philippines (PH) | PHP | 14% | 60% |
| Malaysia (MY) | MYR | 11% | 20% |
| Singapore (SG) | SGD | 6% | 3% |

**What the generated data gets right.** [postgres/prod/checks.sql](postgres/prod/checks.sql) holds 118 checks, all passing at both sizes, and takes about 4 minutes at full size. Run it with `docker exec -i edp-postgres-prod-1 psql -U postgres -d marketplace -f - < postgres/prod/checks.sql`; it prints one row per check with the number of violating rows. Among them:

- Every amount adds up: an order's total from its lines, vouchers, coins and shipping; a checkout's total from its orders; every settlement by the escrow formula; every wallet, coin and ad-credit balance from its ledger, which is never negative; stock on hand from the stock ledger; ad clicks and spend between `ad_clicks` and `ad_daily_stats`.
- The life cycle is consistent: status history matches each order's status and timestamps, payments match cash on delivery, one parcel per shipped order, scans in order, exactly one settlement per completed order, and nothing happens before its cause.
- The shape is realistic, measured at full size: 1.3 orders per checkout; 8.9% of orders cancelled; 8% of cash-on-delivery parcels refused; 3% of delivered orders returned, a fifth of them disputed; 6.9% shipped late; 4.3 scans per parcel; the largest 3% of shops make 52% of sales; 11.11 is 6.4 times a normal day; evenings 2.2 times mornings; ad spend 2.5% of sales at a click-through rate of 2%; the platform keeps about 13.5% of sales in commission, fees and advertising.

Where the generator simplifies, its files say so: an order returned in full ends cancelled; carts are kept for 30 days; prices change at most once a year per variant outside promotions.

**How the data gets there.** In two parts, one after the other:

| | Initial data | Simulated traffic |
|---|---|---|
| What | A year of history, up to the moment of the first start | What happens from then on |
| Where | [postgres/prod/init](postgres/prod/init), plain SQL | [scripts/traffic.sql](scripts/traffic.sql), run by the `traffic` service |
| When | Once, when the `postgres-prod` volume is created | Every 60 seconds while the service runs (`TRAFFIC_INTERVAL_SECONDS` in `.env`), as the application's own database account |
| How it reaches the lakehouse | The first load reads every row | The hourly batch runs pick up rows by their timestamps; Debezium sends every change of the CDC tables, deletes included |
| Settings in `.env` | `SEED_SCALE` | `traffic` in `COMPOSE_PROFILES`, `TRAFFIC_INTERVAL_SECONDS` |

A round of traffic does two things. Orders that are already there move on: they are paid or expire, are packed, scanned, delivered, refused, returned, completed and settled. And new things happen: ad clicks, carts, checkouts, reviews, chats, tickets, users, price changes, live streams, campaigns, shops and listings. At scale 1 that is about 0.6 checkouts a round, more in the evening and three to five times as many on a double day. Buyers, shops and products are drawn from past sales, so new sales have the shape of the seeded ones. After a break the backlog of due steps is worked off over the next rounds, but no orders are placed for the time that was missed.

`make traffic` follows it, `make traffic-stop` and `make traffic-start` pause and resume it. A busier round, for a demonstration: `PGOPTIONS='-c marketplace.traffic_boost=20'` in front of the `psql` call. The simulator creates no new ad campaigns, expires no coins and closes no shops.

### Gold, marts and serving

Every model, and every column of every model, is described in the `_*__models.yml` file of its folder under [dbt/models](dbt/models). 36 critical tables have a check, `one_row_per`: no row is repeated, and no key or date is empty. Amounts are in the market's currency and, wherever markets are added up, also in US dollars at the day's rate. Days are calendar days in the market's own time zone. A sale is an order that was paid for, or is to be paid on delivery, and was not cancelled.

**Gold** is the dimensional model.

| | Models |
|---|---|
| Dimensions (20) | `dim_dates`, `dim_exchange_rates`, `dim_markets`, `dim_categories`, `dim_brands`, `dim_users`, `dim_buyers`, `dim_shops`, `dim_shop_staff`, `dim_products`, `dim_variants`, `dim_logistics_channels`, `dim_payment_methods`, `dim_fulfilment_centres`, `dim_vouchers`, `dim_platform_campaigns`, `dim_shop_promotions`, `dim_ad_campaigns`, `dim_ad_keywords`, `dim_affiliates` |
| Selling (8) | `fct_checkouts`, `fct_orders`, `fct_order_items`, `fct_order_status_changes`, `fct_payments`, `fct_refunds`, `fct_carts`, `fct_product_traffic_daily` |
| Fulfilment (3) | `fct_shipments`, `fct_parcel_scans`, `fct_returns` |
| Money (3) | `fct_settlements`, `fct_wallet_transactions`, `fct_withdrawals` |
| Inventory and catalogue (5) | `fct_inventory_levels`, `fct_inventory_movements`, `fct_product_price_changes`, `fct_listing_status_changes`, `fct_shop_status_changes` |
| Promotions (5) | `fct_voucher_claims`, `fct_voucher_uses`, `fct_coin_transactions`, `fct_campaign_enrolments`, `fct_shop_promotion_items` |
| Advertising and affiliates (5) | `fct_ad_clicks`, `fct_ad_daily`, `fct_ad_credit_transactions`, `fct_affiliate_conversions`, `fct_live_sessions` |
| Trust and service (6) | `fct_product_reviews`, `fct_chats`, `fct_support_tickets`, `fct_penalty_points`, `fct_shop_follows`, `fct_search_keywords_daily` |
| Daily per shop and product (2) | `fct_shop_daily`, `fct_product_daily` |

**Marts**, for the marketplace's own teams. The name starts with the department a mart is for.

| For | With gold, every two hours | Every night |
|---|---|---|
| Commercial (10) | `commercial_kpi_daily`, `commercial_order_funnel_daily`, `commercial_search_trends_weekly` | `commercial_brand_performance`, `commercial_cancellation_analysis`, `commercial_category_performance`, `commercial_executive_summary_monthly`, `commercial_market_summary_monthly`, `commercial_product_performance`, `commercial_traffic_funnel_daily` |
| Sellers (9) | `seller_cohorts`, `seller_concentration`, `seller_shop_health` | `seller_chat_response_performance`, `seller_cross_border_performance`, `seller_fulfilment_sla`, `seller_listing_moderation`, `seller_onboarding_funnel`, `seller_shop_type_performance` |
| Growth (6) | `growth_buyer_cohort_retention`, `growth_buyer_segments`, `growth_new_vs_returning_daily` | `growth_buyer_lifetime_value`, `growth_cart_abandonment`, `growth_users_daily` |
| Marketing (9) | `marketing_campaign_performance` | `marketing_affiliate_leaderboard`, `marketing_affiliate_performance`, `marketing_coin_economy_monthly`, `marketing_live_performance`, `marketing_price_change_activity`, `marketing_shop_promotion_performance`, `marketing_voucher_funnel`, `marketing_voucher_performance` |
| Advertising (3) | `ads_advertiser_summary`, `ads_performance_daily` | `ads_keyword_performance` |
| Logistics (5) | | `logistics_dispute_analysis`, `logistics_fulfilment_centre_activity`, `logistics_inventory_health`, `logistics_performance`, `logistics_returns_by_reason` |
| Finance (7) | `finance_revenue_daily` | `finance_cod_performance`, `finance_payment_failure_analysis`, `finance_payment_method_mix`, `finance_seller_payouts_monthly`, `finance_settlement_reconciliation`, `finance_shipping_subsidy` |
| Customer support (2) | `support_overview_weekly` | `support_ratings_summary` |

A mart is moved to the night by `{{ config(tags=['daily']) }}` at the top of its file.

**Serving**, read by the merchant dashboard. Every table is about one shop or one buyer: its name starts with `shop_` or `buyer_`, and every row says whose it is in `shop_id` or `user_id`. The nightly check `model_conventions` warns about a model that breaks this. The rows of one shop lie together in the files.

| For | Tables |
|---|---|
| A shop | `shop_overview` (one row per shop: the dashboard's header and tiles), `shop_sales_daily`, `shop_product_daily`, `shop_traffic_daily`, `shop_ads_daily`, `shop_operations_daily`, `shop_stock_alerts`, `shop_wallet_daily`, `shop_ratings` |
| A buyer | `buyer_overview`, `buyer_monthly_spend`, `buyer_category_spend` |

### How the tables are laid out

dbt writes gold, marts and serving anew on every run, whole tables or, for 25 of them, whole months. How rows lie in the files is therefore decided by the order they are written in, and every model ends with an `ORDER BY`:

- **The 21 largest facts** (orders, order lines, checkouts, payments, status changes, parcels and scans, settlements, wallet, carts, stock movements, ad clicks and daily results, traffic, chats, coins, voucher claims and uses, follows, and the two daily facts) are partitioned by the month of their date, and sorted inside each month by market and then by the shop or user they are about.
- **Every other gold and marts table** is sorted by its key.
- **Serving tables** are sorted by shop or user.

Table properties set in [dbt/dbt_project.yml](dbt/dbt_project.yml) keep that order in the files: rows are not redistributed before being written, a task may keep one file open per partition, and row groups are small (8 MB in gold and marts, 1 MB in serving) so that a reader skips most of them. A query for one month, one market or one shop then reads only the files, and inside them the row groups, that can hold its rows. This was checked on the files: one partition per month in `gold.fct_orders`, its files split by market where a month has two, and `serving.shop_sales_daily` in one file sorted by shop.

Silver is partitioned by day or month where a table is large (`partition_by` in `sources.yml`), so a merge rewrites the files of the few days it touches.

## Requirements

- Docker Desktop with **12 GB of memory** (Settings → Resources). The default stack needs nearly all of it; **Memory** under [Operations](#operations) has the numbers and how to run with less.
- About 20 GB of disk for images and about 13 GB for data at full size.
- `make`.
- A `.env` file in the repository root, copied from an existing install. It holds every setting and secret, and the repository has no template for it.

## Quick start

```bash
make up      # needs a .env; builds images, starts everything
make dags    # unpauses the DAGs; the pipelines then run on their own
make urls    # lists the UIs
```

The first `make up` builds the Spark, Kyuubi, Airflow and insights images and takes several minutes. It returns once the containers are started. On a new install the source database then generates the marketplace, about 4 minutes at full size; `make ps` shows `postgres-prod` as healthy when it is done, and the services that need it start after it.

After `make dags` the first load takes about 50 minutes at full size: ingestion reads every row into bronze and silver (batch 7 minutes, CDC 13), then `transform_gold` builds gold, 14 of the marts and the serving tables (36 minutes the first time). The dashboard has data once that run has finished. The nightly marts follow at 20:00 UTC; to have them sooner, trigger `transform_marts_daily` in Airflow. For a quick try, set `SEED_SCALE=0.05` in `.env` before the first `make up`: everything then loads in a few minutes.

| UI | Address | Login |
|---|---|---|
| Insights, front page | http://localhost:8090 | none |
| Merchant dashboard | http://localhost:8090/seller | none: pick a shop |
| Buyer page | http://localhost:8090/buyer | none: pick a buyer |
| Internal page | http://localhost:8090/internal | none: keep it inside the company |
| Airflow | http://localhost:8080 | `admin` / `AIRFLOW_ADMIN_PASSWORD` in `.env` |
| Spark master | http://localhost:8085 | none |
| RustFS console | http://localhost:9001 | `rustfsadmin` / `RUSTFS_SECRET_KEY` in `.env` |

`make passwords` prints every login. Query the lakehouse with `make sql` (Spark) or `make serve-sql` (ClickHouse); the source database is on `localhost:5434` (`make psql-prod`).

`make init`, which `make up` runs first, checks that `.env` exists. The repository has no template for it, so a new install needs a `.env` copied from an existing one.

## Starting everything again

All data is kept in Docker volumes, so `make down` loses nothing. To bring the whole platform back:

```bash
make up      # starts every service in dependency order
make ps      # each service should read "healthy"
```

After a reboot or a Docker Desktop restart, Docker starts the services again by itself, because they are set to `restart: unless-stopped`. Run `make ps` to check, and `make up` to start anything that is missing. `make up` is safe to run at any time.

### One service at a time

To bring the platform up step by step, run these from the repository root, in this order. Each command returns once its service is healthy. A service's dependencies start with it, so you can also begin at a later row.

| # | Command | What it starts | Then you can |
|---|---|---|---|
| 0 | `make build` | Nothing yet. Checks that `.env` exists and builds the Spark, Kyuubi, Airflow and insights images. Needed on a new machine, after deleting the images, or after editing [docker/Dockerfile](docker/Dockerfile) or [apps/insights](apps/insights). | |
| 1 | `docker compose up -d --wait postgres-meta` | The metadata database of Polaris and Airflow | |
| 2 | `docker compose up -d --wait postgres-prod` | The source database. On a new install it generates the marketplace first and returns when all of it is loaded, after about 4 minutes. | `make psql-prod` |
| 3 | `docker compose up -d --wait rustfs` | Object storage | Open the console, http://localhost:9001 |
| 4 | `docker compose up -d --wait polaris polaris-setup` | The catalog. `rustfs-setup` and `polaris-bootstrap` run first; `polaris-setup` runs once Polaris is up. | |
| 5 | `docker compose up -d --wait spark-master` | The Spark master | Open http://localhost:8085 |
| 6 | `docker compose up -d --wait spark-worker` | The Spark worker | See the worker listed on the master's page |
| 7 | `docker compose up -d --wait kyuubi` | The SQL endpoint | `make sql` |
| 8 | `docker compose up -d --wait kafka` | The Kafka broker | `make kafka-topics` |
| 9 | `docker compose up -d --wait kafka-connect` | Kafka Connect with Debezium | `make connector`, then `make cdc-status` |
| 10 | `docker compose up -d --wait airflow-apiserver` | Airflow's UI and API. `airflow-init` runs first. | Open http://localhost:8080 |
| 11 | `docker compose up -d --wait airflow-dag-processor` | The process that reads the DAG files | See the five DAGs in the UI |
| 12 | `docker compose up -d --wait airflow-scheduler` | The scheduler, which also runs the tasks | |
| 13 | `docker compose up -d --wait clickhouse clickhouse-setup` | ClickHouse, then its databases and users | `make serve-sql` |
| 14 | `docker compose up -d --wait insights` | The insights app: the internal, seller and buyer pages | Open http://localhost:8090 |
| 15 | `make dags` | Nothing new. Unpauses the DAGs so the pipelines run. | Watch the runs in Airflow |

Notes on the steps:

- **Step 9.** `make connector` registers the Debezium connector and needs step 7. If you skip it, the first run of `ingest_marketplace_cdc` registers it. Debezium captures changes from that moment on; a table's existing rows are loaded by the first run of that DAG.
- **Step 13.** ClickHouse is healthy within seconds. The dashboard answers once `transform_gold` has built the serving tables.
- **Step 15.** Airflow remembers which DAGs are unpaused, so this is needed only on a new install or after `make clean`. Running it again does no harm.
- **Groups.** Steps 1, 3 and 4 are the core. Step 2 is the `source` group and steps 5 to 7 are `spark`; both also start with `airflow`. Steps 8 and 9 are the `cdc` group, 10 to 12 `airflow`, 13 and 14 `clickhouse`, the same names as in `COMPOSE_PROFILES`. `traffic` is left out on purpose for now.
- **Stopping one service.** `docker compose stop <service>` stops it and keeps its data. Its command above starts it again.

## The internal page

http://localhost:8090/internal is for the marketplace's own teams: nine tabs (overview, commercial, growth, sellers, marketing, advertising, logistics, finance, support) with 53 cards on 46 of the marts. Two filters apply to the whole page: one market or all six, and this month or the last 3, 6 or 12. Cards that show something else, such as the last 90 days, say so beside their title, and each card names its mart and when it was built.

The same `insights` service serves all three pages. The internal one logs in to ClickHouse as a user of its own (`insights_internal`, which reads `gold` and `marts`); the seller and buyer pages use `insights_external`, which cannot. It shows no buyer's name or contact details. There is no login: before anyone outside the company can reach that address, `/internal/` needs one.

## The merchant dashboard

http://localhost:8090/seller is the page a seller would open in their seller centre to see how their shop is doing. There is no login in this demo: a picker stands in for it, and searches the 5,992 shops by name or id.

### What it shows

| Tab | What it shows |
|---|---|
| Overview | The shop's type, status, rating, followers, active products and penalty points; sales and orders today, over the last 7 days and over the last 30, each with the change against the period before; the daily sales trend; variants that are out of stock or running low |
| Sales | The best products, and the funnel from visits to add-to-carts to orders |
| Customers | Stars, how many reviews the seller answered, and the lowest rated products |
| Marketing | Advertising: spend, clicks, orders and sales by kind of campaign, and the return on ad spend |
| Service | Late shipment rate, non-fulfilment rate and chat response rate against the marketplace's thresholds (under 10%, under 5%, over 80%) |
| Money | The balance, money still in escrow, ad credit left, and the money in and out per day |

A tab asks its questions when it is opened, not before.

**Period.** The sections that cover a period open on the **last 7 days**. The buttons switch to 30 or 90 days, and the From and To dates choose any range of up to 366 days. Ranges run up to the shop's "today", which is the newest day the serving tables hold for its market, not the clock: a dashboard read a few hours after the last pipeline run still shows whole days. A change against the previous period is left blank when that period starts before the history does.

Every figure is in the shop's own currency. Sales never include cancelled orders. A small line at the foot of the page shows how many questions the page asked and how long each took.

### The buyer page

http://localhost:8090/buyer is what one buyer sees of their own shopping: orders, what they paid and saved, coins, spending month by month and by category. The picker finds a buyer by number. The page shows no name, address or contact details, and none of them is in the tables this app can read.

### How a question is answered

The page asks the API, never the engine. The API ([apps/insights/app](apps/insights/app)) knows a fixed set of questions about one shop or buyer, takes the shop from the address, checks every parameter, and sends ClickHouse one statement on one table of `lakehouse.serving` with the shop's id and literal dates. No statement joins another table:

- What "today" is for each market, and the day its history starts, come from `serving.shop_overview`, which the API reads once a minute and keeps in memory.
- A shop's market is asked once and remembered; a shop never changes market.
- The header and the tiles are the single row of `shop_overview`, which dbt has already computed, previous periods included.

| Endpoint | Parameters |
|---|---|
| `GET /api/shops` | `q` (part of a name or an id), `limit` (1 to 50) |
| `GET /api/shops/{shop_id}/overview` | |
| `GET /api/shops/{shop_id}/sales`, `/traffic`, `/ads`, `/operations`, `/wallet` | A period: `days=N` (1 to 366, default 7), or `start=` and `end=` (at most 366 days) |
| `GET /api/shops/{shop_id}/products` | A period, `limit` (1 to 50) |
| `GET /api/shops/{shop_id}/stock-alerts` | `limit` (1 to 100) |
| `GET /api/shops/{shop_id}/ratings` | `limit` (1 to 50) |
| `GET /api/buyers` | `q` (the first digits of a number), `limit` (1 to 50) |
| `GET /api/buyers/{user_id}/overview`, `/monthly-spend`, `/categories` | `months` (1 to 36), `limit` |
| `GET /healthz` | 200 when ClickHouse answers within 3 seconds |

Every answer carries a `Server-Timing` header with the time spent in the engine and in all. An unknown shop is a 404, a bad parameter a 422. The interactive API description is at http://localhost:8090/docs. More in [apps/insights/README.md](apps/insights/README.md).

### How fast it is

Measured on 2026-12-30 on the development machine (8 cores, 16 GB, 12 GB for Docker), with the marketplace at full size, the pipelines stopped and ClickHouse held to 2 cores. The load test simulates sellers opening the dashboard: each simulated seller picks a shop, busy shops more often, and asks the dashboard's nine questions in turn, as fast as the answers come back. The figures are the middle one of three rounds of 6 seconds per level; no question failed.

| Sellers at once | Straight to ClickHouse: questions per second | median | 95th percentile | Through the API: questions per second | median | 95th percentile |
|---|---|---|---|---|---|---|
| 1 | 66 | 14 ms | 23 ms | 53 | 16 ms | 36 ms |
| 10 | 116 | 88 ms | 160 ms | 74 | 89 ms | 478 ms |
| 50 | 78 | 558 ms | 1,131 ms | 111 | 432 ms | 902 ms |

One seller's page asks nine questions, so about 100 questions a second is some 11 page loads a second. Beyond about ten questions at a time ClickHouse's two cores are busy: answers wait for one another. That is why the API asks at most ten at a time (`INSIGHTS_POOL_SIZE` in [compose/serving.yml](compose/serving.yml)) and lets the others wait.

What these numbers do not cover:

- **How much they vary.** The laptop was in use during the measurement, and the same question took 6 to 31 ms of CPU time within the hour. At 10 sellers, the runs of that night straight to ClickHouse gave between 76 and 216 questions a second. To compare two versions, run them in turn, several times.
- **Compared with StarRocks**, which ClickHouse replaced that day. The two were measured in turn, on the same 2 cores. ClickHouse answered more questions a second in 17 of the 18 pairs; straight to the engine, 1.3 to 2.9 times as many in the middle round. It holds about 1 GB of memory after a load test, where StarRocks held about 3.4 GB.
- **The pipelines running at the same time.** ClickHouse shares the laptop's CPUs with Spark. This has not been measured.
- **Sizing.** On real servers there would be several ClickHouse servers; nothing here says how it scales.

To measure again: `make loadtest` (straight to ClickHouse) or `make loadtest MODE=http` (through the API), with `LEVELS=1,10,25,50,100` and `DURATION=30` to change the defaults. Results are printed and written to `apps/insights/loadtest/results/`.

## Querying

### Spark, for anything

`make sql` opens a prompt on the SQL endpoint. Any JDBC client works too: in DBeaver, create an **Apache Spark** (or Apache Hive) connection to host `localhost`, port `10000`, any username, empty password (`jdbc:hive2://localhost:10000`). The tree shows the namespaces `bronze`, `silver`, `gold`, `marts` and `serving`, with every table, its columns and the table's description.

```sql
SELECT market_code, date_day, orders, gmv_usd, cancellation_rate, cod_share, revenue_usd
FROM marts.commercial_kpi_daily
WHERE date_day >= DATE_SUB(CURRENT_DATE(), 7)
ORDER BY market_code, date_day;

SELECT month_start, orders, buyers, selling_shops, gmv_usd, revenue_usd, take_rate
FROM marts.commercial_executive_summary_monthly
ORDER BY month_start DESC
LIMIT 6;

SELECT market_code, percentile, cumulative_share_of_gmv
FROM marts.seller_concentration
WHERE percentile IN (1, 3, 10, 50)
ORDER BY market_code, percentile;

SELECT op, COUNT(*) FROM bronze.marketplace_orders_cdc GROUP BY op;
```

The endpoint is Apache Kyuubi, which runs the queries on the Spark cluster. Three things about it show up in a client:

- **The first query after a quiet spell is slow.** Kyuubi starts its Spark application on the first connection and stops it after 10 minutes without one. Starting it takes half a minute to a minute.
- **A query can wait for the cluster.** Reading a table needs the cluster's one executor. While an ingestion or maintenance job has it, a query waits until that job ends, usually a minute or two.
- **The application can restart under you.** It exits when its heap fills, and it is the process Linux ends first when Docker runs out of memory. The call in progress fails, and calls keep failing until a new application is up, about a minute later. Reconnect and send the query again.

### ClickHouse, for quick reads of the serving tables

`make serve-sql` opens a prompt on ClickHouse as the read-only user `insights_external`. Any ClickHouse client or driver works: in DBeaver, create a **ClickHouse** connection to host `localhost`, port `8123`, database `lakehouse`, user `insights_external`, password `CLICKHOUSE_EXTERNAL_PASSWORD` from `.env`. The namespace is part of a table's name, so the name goes in backticks: `` lakehouse.`<namespace>.<table>` ``. To browse `gold` and `marts`, log in as `insights_internal` instead.

DBeaver needs two entries under **Driver properties** of that connection:

| Property | Value | Why |
|---|---|---|
| `compress` | `false` | DBeaver's driver (0.6.1) cannot read the way this version of ClickHouse compresses its answers. Without this the login succeeds and everything after it fails |
| `custom_http_params` | `show_data_lake_catalogs_in_system_tables=1,database_datalake_require_metadata_access=0` | ClickHouse leaves the tables of a catalog out of its lists unless asked, so `lakehouse` looks empty. The second setting skips tables the account may not open, instead of failing |

```sql
SELECT shop_id, shop_name, market_code, sales_7d, orders_7d, rating_average
FROM lakehouse.`serving.shop_overview`
ORDER BY sales_7d DESC
LIMIT 10;

SELECT order_date, orders, sales_amount, average_order_value
FROM lakehouse.`serving.shop_sales_daily`
WHERE shop_id = 113 AND order_date >= '2026-11-01'
ORDER BY order_date;
```

Each user reads its own part and can write nothing:

| User | Password in `.env` | Reads | For |
|---|---|---|---|
| `insights_external` | `CLICKHOUSE_EXTERNAL_PASSWORD` | `serving` | The seller and buyer pages, and SQL clients |
| `insights_internal` | `CLICKHOUSE_INTERNAL_PASSWORD` | `gold`, `marts`, `internal_mcp` | The internal page. `gold.dim_users` holds names, emails and phone numbers |
| `internal_mcp_reader` | `CLICKHOUSE_MCP_READER_PASSWORD` | `internal_mcp` | The MCP server of the text-to-sql agent |
| `internal_mcp_writer` | `CLICKHOUSE_MCP_WRITER_PASSWORD` | `gold`, `marts`, `serving` | The agent's dbt project. It writes too, but only the views in `internal_mcp` |

`internal_mcp` is a database in ClickHouse, not a namespace of the lakehouse: views on `gold`, `marts` and `serving` that leave out personal data. For `bronze` and `silver`, use the SQL endpoint (`make sql`); Polaris shows ClickHouse the names of their tables, and refuses it their columns and rows.

ClickHouse differs from Spark in three ways that show up here. `SHOW TABLES FROM lakehouse` lists the tables of all namespaces together, each user seeing its own part; the administrator also sees the names in `bronze` and `silver`, which it cannot open. A table's new version is seen up to a minute after it was written, because its current version is looked up once a minute. And the views Spark can create in the lakehouse cannot be read from ClickHouse.

### The source database

`make psql-prod`, or a PostgreSQL client on `localhost:5434`, database `marketplace`; `make passwords` prints the login.

## Monitoring

There is no single dashboard. Each tool shows its own part:

| To see | Go to |
|---|---|
| Pipeline runs, task logs, retries | Airflow, http://localhost:8080 |
| Spark jobs and SQL queries | Spark master, http://localhost:8085. Queries from dbt and SQL clients: http://localhost:4040, while the SQL endpoint's Spark application is running |
| Files in the lakehouse | RustFS console, http://localhost:9001 |
| Service health and memory | `make ps`, `make mem`, `make logs s=<service>` |
| CDC: connector state, how far Debezium is behind, topic sizes | `make cdc-status` |
| Kafka topics, and the messages on one | `make kafka-topics`, `make kafka-tail TOPIC=marketplace.public.orders` |
| Logins | `make passwords` |

Tools on your machine can reach Kafka at `localhost:29092`.

## Pipelines

| DAG | Runs | What it does |
|---|---|---|
| `ingest_marketplace_batch` | Hourly | The 46 batch tables: source → bronze → silver |
| `ingest_marketplace_cdc` | Twice an hour, at :25 and :55 | Checks the Debezium connector, then the 12 CDC tables: Kafka → bronze → silver |
| `transform_gold` | After every second hourly batch load, if silver has changed since the last gold build or a new day has begun | dbt models and tests for gold, the 14 marts for the day and serving: 84 models in one dbt process, five at a time (`GOLD_THREADS` in [airflow/dags/transform.py](airflow/dags/transform.py)). The log of `dbt_build` shows each model as it starts and ends. A retry repeats only the models that failed and those that wait for them |
| `transform_marts_daily` | Nightly, 20:00 UTC, after midnight in all six markets | dbt models and tests for the 37 marts tagged `daily`, then marks the `marts` asset as refreshed. Then `nightly_checks`, the tests that only warn |
| `maintain_lakehouse` | Nightly, 02:00 UTC | Compacts small files, expires old snapshots, removes unreferenced files |

The DAGs signal each other through Airflow assets, listed under Assets in the Airflow UI with the time and the run of each refresh:

| Asset | Refreshed by | Starts |
|---|---|---|
| `silver_marketplace` | `ingest_marketplace_batch`, when gold is due; on a new install, the load that completes silver | `transform_gold` |
| `gold`, `serving` | `transform_gold` | Nothing; they show when each layer was last refreshed |
| `marts` | `transform_gold` for the marts it builds, `transform_marts_daily` for the nightly ones | Nothing |

All Spark and dbt tasks share the Airflow pool `spark`, which has five slots. A nightly mart takes one, so up to five are built side by side. The gold build, which builds five models at a time in one process, and every ingestion or maintenance job take all five: the Spark worker has memory for one executor at a time, and silver must not change while dbt reads it. dbt tasks rank ahead of ingestion tasks waiting for the slots, so a dbt run goes through in one piece. The number of slots is set in two places that must agree: `SPARK_POOL_SLOTS` in [airflow/dags/platform_tasks.py](airflow/dags/platform_tasks.py) and `airflow pools set` in [compose/airflow.yml](compose/airflow.yml).

**Measured at full size.** The ingestion and maintenance times are from 2026-11-28, from a new install with the pipelines starting together; they run from the start of a DAG run to its end, so they include waiting for the slots. The gold and nightly times are from 2026-12-28, with the simulator running and the machine otherwise quiet.

| Run | First run | Later runs |
|---|---|---|
| `ingest_marketplace_batch` | 7.0 minutes: bronze 2.6, silver 2.9 | 1.1 to 3.0 minutes when the slot was free |
| `ingest_marketplace_cdc` | 13.3 minutes, the existing rows read straight from the source: bronze 1.6, silver 4.8 | 2.3 minutes of work in the one later run that completed |
| `transform_gold` | 36 minutes, before the changes of [PLAN.md](PLAN.md) section 12.11 | 14.8 minutes. The slowest models: `dim_buyers` 2.9 minutes, `buyer_overview` 2.4, `buyer_category_spend` 2.4, `fct_shop_daily` 2.3, `fct_order_status_changes` 2.2 |
| `transform_marts_daily` | 11.8 minutes for the 37 marts, then about a minute for the checks | |
| `maintain_lakehouse` | 3.8 minutes, 1.5 of them work. It ran before silver was built, so a routine night will take longer | Not measured |

While gold is being built, every two hours, ingestion waits. Spark's four cores are then 89% busy and the whole machine is close to its limit, so more models at a time would not make it faster; heavy queries on ClickHouse at the same moment make it slower.

Tables refresh at different speeds, so gold can briefly hold an order whose user, shop, product or voucher has not arrived yet (orders come by CDC within minutes, the others with the hourly batch). The dbt checks that compare such a fact with its dimension therefore warn instead of failing, and run once a night (`nightly_checks` in `transform_marts_daily`); the gap closes on the next batch load.

**What keeps a refresh cheap:**

- The silver build remembers the last bronze snapshot it read and reads only what was appended after it.
- Large silver tables are partitioned by day or month, so a merge rewrites the files of the few days it touches.
- Gold is built at most every two hours, and only when it would change: `transform_gold` does not start if no silver table has changed since its last run and the day is the same. How often is `GOLD_EVERY` in [airflow/dags/gold_refresh.py](airflow/dags/gold_refresh.py).
- 25 tables (15 facts, 4 marts and 6 serving tables) replace only the months that can have changed. Each names what its rows depend on, and the run starts at the earliest month a change can have touched, so a late refund, a corrected exchange rate or a product moved to another category still reaches the old months. The result is the same as a full rebuild. After a change to a model's SQL, or to a model it reads from, the next run rebuilds it in full by itself. [dbt/macros/incremental.sql](dbt/macros/incremental.sql) explains how; `make run-dbt ARGS=--full-refresh` forces a full rebuild of everything.
- The other gold tables, the marts and the other serving tables are rebuilt in full, laid out as described under [How the tables are laid out](#how-the-tables-are-laid-out). Most take a few seconds.
- Marts that only hold monthly totals are built once a night, and the 28 tests that only warn, one per link from a fact to a dimension, run then too.
- Only 36 critical tables are checked in a gold run, with one query each ([dbt/tests/generic/one_row_per.sql](dbt/tests/generic/one_row_per.sql)): the dimensions, the facts that carry orders and money, the two daily facts and the overview tables of shops and buyers. 351 checks took almost half of the work of a run. An unexpected status value, or an empty column that is not a key or a date, is no longer noticed.
- `make run-dbt` and the nightly checks warn (`model_conventions`) when a model sorts by a calculated time, is incremental without a partition per month, or reads from a mart. The first two made runs slow or unsafe before.

## Ingestion

[ingestion/sources.yml](ingestion/sources.yml) lists every ingested table and its method. Both methods, the silver build, the Debezium connector and the DAGs read this file.

| | Batch (default) | CDC |
|---|---|---|
| How | Reads rows changed since the last run, by `watermark_column` | Reads the database's change log through Debezium |
| Freshness | The DAG schedule (hourly) | The DAG schedule (twice an hour). Gold is built every two hours at most, so loading more often would not make it fresher |
| Hard deletes | Seen only for tables without a watermark, which are reloaded in full | Captured |
| First load | Reads the whole table, a large one in parallel key ranges | Reads the whole table the same way; Debezium only ever sends changes |
| Use it for | Most tables | Large tables that change often, tables where deletes matter |

**The replication slot.** Debezium reads the change log through a replication slot in Postgres, which holds back the log the connector has not confirmed yet, up to `max_slot_wal_keep_size` (4 GB). The slot only moves forward when a change to a captured table passes through it. Log written for other tables, by the batch tables' activity or by vacuum, would pile up behind a quiet slot until Postgres drops it and CDC stops. So the connector updates one row of a table `cdc_heartbeat` every minute: the table is in the publication but not in `sources.yml`, so the change travels through the slot and nothing is ingested from it. If the slot is ever lost all the same, see **CDC stopped** under [Operations](#operations).

### Add a batch table

Add it to `sources.yml`. The next run of `ingest_marketplace_batch` loads it.

```yaml
      wishlists:
        primary_key: [wishlist_id]
        watermark_column: updated_at   # leave out to reload the table in full each run
        partition_by: days(created_at) # only for a large table; see the notes in the file
```

### Add a CDC table

1. In the source database: `ALTER PUBLICATION edp_cdc ADD TABLE <table>;`
2. Add the table to `sources.yml` with `method: cdc`.
3. Run `make connector`, or wait for the next `ingest_marketplace_cdc` run. Changes are captured from this point, and that run loads the rows that already existed.

Column types for CDC tables are read from the source table, so there is nothing else to declare. Table and column descriptions are copied from the source's `COMMENT`s when the bronze and silver tables are created.

### Add a model

Add a `.sql` file under [dbt/models](dbt/models), in `gold`, `marts` or `serving`, and describe it in the folder's `.yml` file: a description for the model and every column. Give it the `one_row_per` test ([dbt/tests/generic](dbt/tests/generic)) only if a repeated or lost row would change totals people act on. End the model with an `ORDER BY`, and give a fact of more than about a million rows `{{ config(partition_by=['months(<date>)']) }}`. If building it takes much longer than dbt needs to start, make it incremental by naming everything its rows depend on; [dbt/macros/incremental.sql](dbt/macros/incremental.sql) shows how. A new source table also needs a staging model in [dbt/models/staging/marketplace](dbt/models/staging/marketplace) and an entry in its `_marketplace__sources.yml`. Try it with `make run-dbt`. The next `transform_gold` run builds it, or `transform_marts_daily` if it is tagged `daily`; there it gets a task of its own.

A serving table is a contract with the insights app: change its columns only together with [apps/insights/app/queries.py](apps/insights/app/queries.py).

SQL in this repository is written with keywords, types and function names in upper case, names in lower case, and one space between tokens.

### Run a step by hand

`make run-batch`, `make run-cdc`, `make run-silver`, `make run-dbt` and `make run-maintenance` run the same code the DAGs run. `make run-dbt` builds every model, the daily marts included. Every ingestion step is safe to repeat: a second run adds nothing.

## Operations

**Memory.** Measured during the first load at full size, sampled every 20 seconds, with the dashboard and StarRocks, the serving engine until 2026-12-30, running: the containers held about 7.1 GB between runs and 8.9 GB at most, the VM never had less than 2.3 GB free, and swap was all but full at the worst moment. Linux killed nothing, though the SQL endpoint's Spark application ran out of its own heap (see below). That is close to the edge: the Spark worker runs one executor at a time (`SPARK_WORKER_MEMORY` in `.env`), and StarRocks was capped at 3 GB. ClickHouse, which replaced it, has the same cap and uses less: about 1 to 1.5 GB after a load test. A full load has not been measured with it. `make mem` shows use per container.

**When the SQL endpoint runs out of heap.** The Spark application behind Kyuubi has a 1 GB heap (`spark.driver.memory` in [kyuubi/conf/kyuubi-defaults.conf](kyuubi/conf/kyuubi-defaults.conf)). If it fills up, the application exits and Kyuubi starts a new one; the dbt model under way fails and is retried, so that model is not at fault. This happened in every full-size gold run until 2026-12-28, when all queries began to share one Spark session (`kyuubi.engine.user.isolated.spark.session`). To check:

```bash
docker exec edp-kyuubi-1 sh -c 'grep -H OutOfMemoryError /opt/kyuubi/work/*/kyuubi-spark-sql-engine.log*'
```

**When Docker runs out of memory.** No container limit protects the total. When all of Docker's memory is in use and its 1 GB of swap is full, Linux ends the largest process, which here is usually the Spark application behind the SQL endpoint: calls from a SQL client hang and fail for about two minutes, and a dbt task under way is retried. To check whether it happened:

```bash
docker run --rm --privileged --pid=host alpine dmesg | grep "Out of memory"
```

The Spark worker, Kyuubi and Airflow containers set `MALLOC_ARENA_MAX=2` to hold down what their processes use outside the heap. If it still happens, give Docker more memory or swap (Settings → Resources), or stop the `clickhouse` group while you are not using the dashboard.

**CDC stopped.** If `ingest_marketplace_cdc` fails on its `connector` task with "Unable to obtain valid replication slot", Postgres has dropped the slot, usually because far more log was written than the slot could hold back. This happened once, during the first full-size load, before the heartbeat existed. `make cdc-status` shows the slot's state; `state=lost` means it is gone. To recover:

```bash
curl -X PUT localhost:8083/connectors/marketplace-cdc/stop
curl -X DELETE localhost:8083/connectors/marketplace-cdc/offsets
docker exec edp-postgres-prod-1 psql -U postgres -d marketplace -c "SELECT pg_drop_replication_slot('edp_marketplace')"
make connector
curl -X PUT localhost:8083/connectors/marketplace-cdc/resume
```

Changes made to the CDC tables between the loss and the restart are not in Kafka. While nothing writes to the source, as now, there are none; with the simulator running, the affected tables need `make cdc-snapshot TABLE=<table>`.

**A smaller marketplace.** Set `SEED_SCALE` in `.env` before the first start, for example `0.05`. To change it later, the source database has to be generated again: `make clean` deletes every volume, and the next `make up` starts from nothing.

**After the laptop sleeps.** Airflow does not replay every run it missed; the next run catches up, because each ingestion step continues from where it stopped. A run that starts in the first minute after waking can fail on expired storage credentials; it is retried automatically.

**Stopping.** `make down` stops everything, removes the containers and keeps all data. `docker compose stop` stops the containers and leaves them in place. After either, [Starting everything again](#starting-everything-again) brings the platform back. `make clean` deletes every volume after asking for confirmation.

**Retention.** Bronze and silver keep 7 days of snapshots, so time travel reaches back 7 days there. Gold, marts and serving keep 1 day: they are rewritten all the time and can always be rebuilt from silver. Change this in [airflow/dags/maintenance.py](airflow/dags/maintenance.py) by passing `--snapshot-retention-days` or `--retention-overrides`.

**Rebuilding silver.** `make run-silver ARGS=--full-refresh` rebuilds silver from bronze. Add `--tables orders,payments` to `ARGS` to rebuild only some.

**ClickHouse.** Its server settings are in [clickhouse/server.xml](clickhouse/server.xml): cache sizes for a laptop, and only the log of queries kept, for a week. Its databases, users and their limits are defined by [clickhouse/setup.sh](clickhouse/setup.sh), which `clickhouse-setup` runs at every start and which is safe to run again: `docker compose up clickhouse-setup`. Change a password in `.env` and run it to apply the change. Deleting the volume `clickhouse-data` loses the views in `internal_mcp`, which the text-to-sql agent's dbt project builds again, and the agent's traces, which nothing brings back.

**What the text-to-sql agent keeps here.** The agent is a project of its own and uses this platform's stores. In `postgres-meta`: the databases `analytics_agent` (its chats) and `langfuse`. In ClickHouse: the databases `internal_mcp` (its views) and `langfuse` (its traces). In RustFS: the bucket `langfuse`. Its own scripts create them, each with a user that reaches nothing else, and `make clean` deletes them with everything else.

**Upgrading.** Image versions are in `.env`. Library versions (Iceberg jars, dbt, Cosmos) are in [docker/Dockerfile](docker/Dockerfile); run `make build` after changing them. Spark is held at 4.1 because Iceberg 1.12 publishes no runtime for a newer Spark.

## Current state and known gaps

The marketplace replaced the original single shop on 2026-11-28. The design, the decisions and the build record are in [PLAN.md](PLAN.md), section 12. This is where things stood on 2026-12-28:

| | State |
|---|---|
| Source, ingestion, gold, marts, serving | Built and loaded at full size, all 121 models. The last `transform_gold` built its 84 models in 14.8 minutes and passed its 36 checks |
| Incremental tables | 25 tables replace only recent months. They have not been compared row by row with a full rebuild |
| SQL endpoint's memory | It ran out of heap in earlier gold runs, because every query left a Spark session behind. Queries now share one session; no failure since, over two gold runs and one nightly run |
| Merchant dashboard | Working on the full-size serving tables, measured as above. The date range was added last: its API is tested, the page has been fixed for a browser that kept an old copy of the script, but it has not been tried in a browser since. Hard-refresh the page once (Cmd+Shift+R) |
| CDC | Repaired after the slot was lost during the first full-size load, and the heartbeat now keeps the slot moving. The connector and the slot are healthy, and the DAG's `connector` check has passed since, but the stack was stopped before a run got as far as loading bronze and silver |
| Traffic simulator | **Not rewritten.** [scripts/traffic.sql](scripts/traffic.sql) belongs to the old shop and fails on these tables, so `traffic` is off and the source does not change after it is generated. Until it is rewritten, CDC and the incremental batch loads have nothing new to carry |
| Access control for the marketplace's own people | Designed (Apache Ranger with Kyuubi's Spark plugin, [PLAN.md](PLAN.md) section 11), not built |
| The dashboard while the pipelines run, and a routine night of `maintain_lakehouse` | Not measured at full size |

## Security

This setup is for one machine. Before putting it on a shared server, note what is missing. [PRODUCTION.md](PRODUCTION.md) describes what changes for production, component by component.

- Every port is bound to `127.0.0.1`. `HOST_BIND` in `.env` controls this.
- There is no TLS between services.
- The Spark SQL endpoint has no authentication.
- **The merchant dashboard has no login.** Anyone who reaches it can open any shop. What it does have: the browser only talks to the API, the API only asks a fixed set of questions about the shop in the address, with every parameter checked and bound, and it logs in to ClickHouse as `insights_external`, which can only read, and only `serving`.
- **ClickHouse** reads the catalog as `svc_serving`, which Polaris lets open the `gold`, `marts` and `serving` namespaces and nothing else (of the others it sees the names of the tables), and reads files with the short-lived credentials Polaris hands out per table. It holds no storage key. Its users are held to their own part by grants and by a read-only setting (see [Querying](#querying)). Its administrator can read whatever `svc_serving` can.
- Secrets are in `.env` and are passed to containers as environment variables.
- Polaris uses the RustFS admin keys to issue short-lived credentials. Spark, dbt and ClickHouse never hold storage keys; they authenticate to Polaris with their own accounts.
- Columns with personal data (users' email, name and phone, addresses) are described as such, but nothing masks or restricts them yet.
- There are no backups.

## Repository layout

```
Makefile              every command this README uses; `make help` lists them
docker-compose.yml    includes compose/*.yml
compose/              services, one file per area
docker/               Spark, Kyuubi and Airflow images
postgres/prod/init/   the marketplace: schema, seed and accounts of the source database
postgres/prod/checks.sql  118 consistency checks on the generated data
postgres/meta/init/   databases of Polaris and Airflow
polaris/              catalog, namespaces, roles and service accounts
ingestion/            sources.yml and the Debezium connector config
spark/jobs/           batch ingest, CDC ingest, silver build, maintenance
spark/conf/           Spark settings shared by the cluster and Airflow
kyuubi/conf/          settings of the SQL endpoint
clickhouse/           ClickHouse's settings, and its databases and users
apps/insights/        the merchant dashboard, its API, and the load test
airflow/dags/         the five DAGs
dbt/                  staging, gold, marts and serving models, their descriptions and tests
scripts/              .env check, traffic simulator, Kafka topic viewer
PLAN.md               the design, the decisions behind it and what was measured
PRODUCTION.md         what changes to run it in production
```
