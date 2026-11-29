# E2E Data Platform

An open lakehouse that runs on one machine with Docker Compose. It ingests the operational database of a simulated online marketplace by incremental batch and by change data capture, builds bronze, silver, gold, marts and serving layers as Iceberg tables, and serves two kinds of reader from the same tables:

- **The marketplace company's own people**, who query everything through Spark: analysts in a SQL client, and dbt, which builds the models.
- **The marketplace's sellers**, who open a dashboard of their own shop. It is answered by StarRocks, an engine built for many short queries, reading the same Iceberg tables.

The source is modelled on Shopee and Lazada: about 6,000 shops selling to 400,000 users in six South-East Asian countries, with checkouts split into one order per shop, cash on delivery, escrow and seller wallets, vouchers and coins, mega-sale days, sellers' advertising, parcels scanned on their way, returns and disputes. A year of history is generated on first start: 36 million rows in 58 tables.

**Contents:** [Architecture](#architecture) · [The data](#the-data) · [Requirements](#requirements) · [Quick start](#quick-start) · [Starting everything again](#starting-everything-again) · [The merchant dashboard](#the-merchant-dashboard) · [Querying](#querying) · [Monitoring](#monitoring) · [Pipelines](#pipelines) · [Ingestion](#ingestion) · [Catalog](#catalog) · [Operations](#operations) · [Current state and known gaps](#current-state-and-known-gaps) · [Security](#security) · [Repository layout](#repository-layout)

## Architecture

### Two ways in, one copy of the data

```
 Merchants, buyers ──► insights app ──► StarRocks ──┐
                                                    ├──► Polaris ──► Iceberg on RustFS
 Analysts, dbt ──────► Kyuubi ────────► Spark ──────┘
 Airflow ─────────────────────────────► Spark jobs: ingestion, silver, maintenance
```

There is one copy of every table, in Iceberg on RustFS, and one catalog, Polaris, that says where each table is and who may read it. Two engines read it:

- **Spark**, through the SQL endpoint Kyuubi, for the platform's own work and its people: the ingestion jobs, dbt's models, and any query an analyst writes. It can read and write everything.
- **StarRocks**, for applications: many small queries at once, each about one shop or one buyer. It stores no data and can only read the `gold`, `marts` and `serving` tables. The insights app sends it a fixed set of questions; a seller's browser only ever talks to the app.

### Data flow

```
        traffic   stands in for the application, writes every 15 seconds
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
 │                                                                     13 tables    │
 │                                                                                  │
 │  Polaris   catalog: finds each table, controls access, issues storage keys       │
 │  RustFS    object storage (S3 API): the tables' data and metadata files          │
 └────────────────────────────────────────┬─────────────────────────────────────────┘
                                          │                       merchants, buyers
                                          │  reads gold, marts, serving       │
                                          ▼                                   ▼
 ┌─ SERVING ────────────────────────────────────────────────────────────────────────┐
 │  StarRocks      SQL engine for applications. It stores nothing: it queries the   │
 │                 Iceberg tables through Polaris                                   │
 │  Insights app   the merchant dashboard and its API: a fixed set of questions,    │
 │                 one shop at a time                                               │
 └──────────────────────────────────────────────────────────────────────────────────┘

 ┌─ ORCHESTRATION ──────────┐ ┌─ CATALOG ───────────────┐ ┌─ PLATFORM STATE ────────┐
 │  Airflow                 │ │  DataHub (optional)     │ │  postgres-meta          │
 │  schedules and runs      │ │  metadata and lineage   │ │  databases of Polaris,  │
 │  every pipeline above    │ │  of everything above    │ │  Airflow and DataHub    │
 └──────────────────────────┘ └─────────────────────────┘ └─────────────────────────┘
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
| Marts | `marts` | dbt | 51 datasets for the marketplace's own teams: 25 rebuilt every hour, 26 every night. |
| Serving | `serving` | dbt | 13 tables shaped for the merchant dashboard, one shop or buyer at a time, sorted by shop or user. |

### How a refresh runs

```
   every 10 minutes                           every hour
 ┌─ ingest_marketplace_cdc ───────────┐     ┌─ ingest_marketplace_batch ─────────┐
 │  connector   Debezium is capturing │     │  bronze      source → bronze       │
 │  bronze      Kafka → bronze        │     │  silver      bronze → silver       │
 │  silver      bronze → silver       │     │                                    │
 └──────────────────┬─────────────────┘     └──────────────────┬─────────────────┘
                    │  CDC tables fresh                        │  batch tables fresh
                    └─────────────────────┬────────────────────┘
                                          │  once both have happened
                                          ▼
                  ┌─ transform_gold ───────────────────────────────┐
                  │  dbt         builds and tests gold, the hourly │
                  │              marts and the serving tables      │
                  │  dbt_docs    hands the results to the catalog  │
                  └───────────────────────┬────────────────────────┘
                                          │  gold fresh
                                          ▼
                  ┌─ catalog_datahub ──────────────────────────────┐
                  │  loads DataHub. It has no schedule while       │
                  │  DataHub is switched off                       │
                  └────────────────────────────────────────────────┘

   every night, 20:00 UTC                     every night, 02:00 UTC
 ┌─ transform_marts_daily ────────────┐     ┌─ maintain_lakehouse ───────────────┐
 │  dbt   builds and tests the marts  │     │  maintain_tables                   │
 │        tagged daily                │     │  compacts small files, expires old │
 │                                    │     │  snapshots, removes orphan files   │
 └────────────────────────────────────┘     └────────────────────────────────────┘

   Every Spark and dbt task takes the one slot of the pool `spark` in turn.
```

Airflow has six DAGs. The two ingestion DAGs run on a clock. `transform_gold` starts once both have refreshed silver since its last run, which in practice is once an hour, after the batch load. `catalog_datahub` would follow it, but has no schedule while DataHub is switched off. `transform_marts_daily` and `maintain_lakehouse` run once a night. Schedules and timings are under [Pipelines](#pipelines).

### Services

The core always runs. The other groups are optional and are chosen by `COMPOSE_PROFILES` in `.env`; the default is `airflow,cdc,starrocks`. The definitions are in [compose/](compose/), one file per area: `storage.yml`, `lakehouse.yml`, `streaming.yml`, `airflow.yml`, `serving.yml` and `datahub.yml`.

| Group | Service | On `localhost` | Memory limit | Keeps its data in |
|---|---|---|---|---|
| Core | `postgres-meta` | 5433 | 512 MB | Volume `postgres-meta-data` |
| | `postgres-prod` | 5434 | 2 GB | Volume `postgres-prod-data` |
| | `rustfs` | 9000 (S3 API), 9001 (console) | 512 MB | Volume `rustfs-data` |
| | `polaris` | 8181 | 768 MB | `postgres-meta` |
| | `spark-master` | 8085 (UI) | 512 MB | Nothing |
| | `spark-worker` | 8086 (UI) | 2 GB | Nothing |
| | `kyuubi` | 10000 (JDBC), 4040 (Spark UI) | 2.5 GB | Nothing |
| `cdc` | `kafka` | 29092 | 768 MB | Volume `kafka-data` |
| | `kafka-connect` | 8083 | 1 GB | Kafka |
| `airflow` | `airflow-apiserver` | 8080 (UI) | 1.25 GB | `postgres-meta` |
| | `airflow-scheduler` | | 2.5 GB | `postgres-meta`, and the volumes `airflow-logs`, `dbt-state` and `spark-checkpoints` |
| | `airflow-dag-processor` | | 768 MB | `postgres-meta` |
| `starrocks` | `starrocks` | 9030 (SQL, MySQL protocol), 8030 (UI) | 3 GB | Volumes `starrocks-meta` and `starrocks-storage`: its users and the catalog definition, no lakehouse data |
| | `insights` | 8090 (dashboard and API) | 512 MB | Nothing |
| `datahub` | `opensearch` | | 1.25 GB | Volume `opensearch-data` |
| | `datahub-gms` | 8088 (API) | 2 GB | `postgres-meta` and OpenSearch |
| | `datahub-frontend` | 9002 (UI) | 768 MB | Nothing |
| `traffic` | `traffic` | | 64 MB | Nothing |

`datahub` and `traffic` are off by default; [Current state and known gaps](#current-state-and-known-gaps) says why. `kafka` also starts with the `datahub` group, because DataHub sends its internal events through it. The memory limits add up to more than Docker has: each one stops a single service from growing without bound, and none of them protects the total. See **Memory** under [Operations](#operations).

### What each component does

"Runs as" gives the Compose service names, which are the names to use with `make logs s=<service>` and `docker compose`.

| Component | Version | Runs as | What it does here |
|---|---|---|---|
| PostgreSQL (source) | 18 | `postgres-prod`, `traffic` | The marketplace's operational database, which the platform ingests. Logical replication is switched on so that Debezium can read its change log. `traffic` stands in for the application and writes to it every 15 seconds, once its script is rewritten for the marketplace. |
| Debezium | 3.7.1 | `kafka-connect` | Reads the source's write-ahead log and publishes every insert, update and delete on the CDC tables to Kafka, one topic per table. It is a connector inside a Kafka Connect worker. |
| Apache Kafka | 4.2.2 | `kafka` | Keeps the change events until the CDC job loads them. One broker. |
| Apache Spark | 4.1.4 | `spark-master`, `spark-worker` | The processing engine of the platform. The master hands out work and the worker runs it. It runs the ingestion, silver and maintenance jobs that Airflow submits, and every query that arrives through Kyuubi. |
| Apache Kyuubi | 1.12.0 | `kyuubi` | The SQL endpoint for people and for dbt (JDBC, `localhost:10000`). It runs their queries on Spark, and lets SQL clients browse the lakehouse tables. |
| Apache Iceberg | 1.12.0 | a library inside Spark and StarRocks | The table format. A table is a set of Parquet data files plus metadata that records every snapshot of it. That is what gives the lakehouse transactions, `MERGE`, schema changes and time travel, and lets two engines read the same tables. |
| Apache Polaris | 1.9.0 | `polaris` | The Iceberg REST catalog. It records which tables exist and where each one's current metadata is, decides who may read or write what, and hands engines short-lived storage credentials. |
| RustFS | 1.0.6 | `rustfs` | Object storage with an S3 API. It holds every lakehouse file, data and metadata, in the bucket `lakehouse`. |
| dbt | core 1.12.7, spark 1.11.1 | inside Airflow tasks | Builds the gold, marts and serving tables from silver as SQL models, and tests them. It sends its SQL through Kyuubi. |
| Cosmos | 1.16.0 | inside Airflow | Turns the dbt project into Airflow tasks: one per model, which builds it and runs its tests, and one per test that compares two models. |
| Apache Airflow | 3.4.0 | `airflow-apiserver`, `airflow-scheduler`, `airflow-dag-processor` | Orchestration. The scheduler starts the DAG runs and runs their tasks itself, so Spark drivers and dbt run in its container. The API server serves the UI. The DAG processor reads the DAG files. |
| StarRocks | 4.1.8 | `starrocks` | The engine for applications. It reads the `gold`, `marts` and `serving` tables through an external catalog on Polaris and runs queries on its own processes, in parallel and with caches. It stores nothing of its own. The all-in-one image runs its two processes in one container: a frontend that plans queries and a backend that runs them. |
| Insights app | this repository | `insights` | The merchant dashboard and the API behind it, in Python ([apps/insights](apps/insights)). It asks StarRocks a fixed set of questions about one shop at a time. |
| DataHub | 1.9.1 | `datahub-gms`, `datahub-frontend`, `opensearch` | The catalog: tables, columns, owners, a glossary and lineage. Switched off; its metadata still describes the old shop. |
| PostgreSQL (metadata) | 18 | `postgres-meta` | The platform's own state, in three databases: `polaris`, `airflow` and `datahub`. It holds no business data. |

Six more containers run at every start, do one setup task and exit:

| Container | Sets up |
|---|---|
| `rustfs-setup` | The `lakehouse` bucket in RustFS |
| `polaris-bootstrap` | Polaris's realm and root account |
| `polaris-setup` | The catalog; its namespaces (`bronze`, `silver`, `gold`, `marts`, `serving`, `default`); the roles; and three service accounts: `svc_engine` (Spark and dbt, read and write), `svc_reader` (DataHub, read only) and `svc_serving` (StarRocks, read only, `gold`, `marts` and `serving` only) |
| `airflow-init` | Airflow's database, the admin user and the `spark` pool |
| `starrocks-setup` | StarRocks's root password on a new install, the external catalog `lakehouse` on Polaris, and the read-only user `app` that the insights app logs in as |
| `datahub-system-update` | DataHub's tables, Kafka topics and search indices |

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

The `traffic` service is meant to keep the marketplace trading while the platform runs. Its script, [scripts/traffic.sql](scripts/traffic.sql), has not been rewritten for the marketplace yet, so the group is off and the source does not change after it is generated. See [Current state and known gaps](#current-state-and-known-gaps).

### Gold, marts and serving

Every model, and every column of every model, is described in the `_*__models.yml` file of its folder under [dbt/models](dbt/models), with 480 tests between them. Amounts are in the market's currency and, wherever markets are added up, also in US dollars at the day's rate. Days are calendar days in the market's own time zone. A sale is an order that was paid for, or is to be paid on delivery, and was not cancelled.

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

**Marts**, for the marketplace's own teams.

| For | Every hour | Every night |
|---|---|---|
| Commercial | `kpi_daily`, `market_summary_monthly`, `order_funnel_daily`, `new_vs_returning_daily`, `category_performance`, `campaign_performance`, `revenue_daily` | `executive_summary_monthly`, `brand_performance`, `product_performance`, `traffic_funnel_daily`, `cancellation_analysis`, `cod_performance` |
| Sellers | `shop_health`, `seller_cohorts`, `seller_concentration`, `listing_moderation` | `seller_onboarding_funnel`, `shop_type_performance`, `cross_border_performance`, `fulfilment_sla`, `chat_response_performance` |
| Buyers | `buyer_cohort_retention`, `buyer_segments` | `buyer_lifetime_value`, `user_growth_daily`, `cart_abandonment` |
| Marketing | `voucher_performance`, `affiliate_performance`, `live_performance` | `voucher_funnel`, `coin_economy_monthly`, `affiliate_leaderboard`, `shop_promotion_performance`, `price_change_activity` |
| Advertising | `ads_performance_daily`, `advertiser_summary` | `ad_keyword_performance` |
| Logistics | `logistics_performance`, `returns_by_reason` | `dispute_analysis`, `inventory_health`, `fulfilment_centre_activity` |
| Finance | `settlement_reconciliation`, `payment_method_mix` | `seller_payouts_monthly`, `shipping_subsidy`, `payment_failure_analysis` |
| Service | `support_overview_weekly`, `ratings_summary`, `search_trends_weekly` | |

A mart is moved to the night by `{{ config(tags=['daily']) }}` at the top of its file.

**Serving**, read by the merchant dashboard. Each table has the shop or the buyer as its first key, and the rows of one shop lie together in the files.

| For | Tables |
|---|---|
| A shop | `shop_overview` (one row per shop: the dashboard's header and tiles), `shop_sales_daily`, `shop_product_daily`, `shop_traffic_daily`, `shop_ads_daily`, `shop_operations_daily`, `shop_stock_alerts`, `shop_wallet_daily`, `shop_ratings` |
| A buyer | `buyer_overview`, `buyer_monthly_spend`, `buyer_category_spend` |
| Status | `data_status`: one row per market with the newest day the tables hold, which is what "today" means on the dashboard, and the day their history starts |

### How the tables are laid out

dbt rebuilds gold, marts and serving in full on every run, so how rows lie in the files is decided by the order they are written in, and every model ends with an `ORDER BY`:

- **The 21 largest facts** (orders, order lines, checkouts, payments, status changes, parcels and scans, settlements, wallet, carts, stock movements, ad clicks and daily results, traffic, chats, coins, voucher claims and uses, follows, and the two daily facts) are partitioned by the month of their date, and sorted inside each month by market and then by the shop or user they are about.
- **Every other gold and marts table** is sorted by its key.
- **Serving tables** are sorted by shop or user.

Table properties set in [dbt/dbt_project.yml](dbt/dbt_project.yml) keep that order in the files: rows are not redistributed before being written, a task may keep one file open per partition, and row groups are small (8 MB in gold and marts, 1 MB in serving) so that a reader skips most of them. A query for one month, one market or one shop then reads only the files, and inside them the row groups, that can hold its rows. This was checked on the files: one partition per month in `gold.fct_orders`, its files split by market where a month has two, and `serving.shop_sales_daily` in one file sorted by shop.

Silver is partitioned by day or month where a table is large (`partition_by` in `sources.yml`), so a merge rewrites the files of the few days it touches.

## Requirements

- Docker Desktop with **12 GB of memory** (Settings → Resources). The default stack needs nearly all of it; **Memory** under [Operations](#operations) has the numbers and how to run with less.
- About 20 GB of disk for images and about 13 GB for data at full size.
- `make`.

## Quick start

```bash
make up      # creates .env with generated secrets, builds images, starts everything
make dags    # unpauses the DAGs; the pipelines then run on their own
make urls    # lists the UIs
```

The first `make up` builds the Spark, Kyuubi, Airflow and insights images and takes several minutes. It returns once the containers are started. On a new install the source database then generates the marketplace, about 4 minutes at full size; `make ps` shows `postgres-prod` as healthy when it is done, and the services that need it start after it.

After `make dags` the first load takes about 50 minutes at full size: ingestion reads every row into bronze and silver (batch 7 minutes, CDC 13), then `transform_gold` builds gold, the hourly marts and the serving tables (36 minutes the first time). The dashboard has data once that run has finished. The nightly marts follow at 20:00 UTC; to have them sooner, trigger `transform_marts_daily` in Airflow. For a quick try, set `SEED_SCALE=0.05` in `.env` before the first `make up`: everything then loads in a few minutes.

| UI | Address | Login |
|---|---|---|
| Merchant dashboard | http://localhost:8090 | none: pick a shop |
| Airflow | http://localhost:8080 | `admin` / `AIRFLOW_ADMIN_PASSWORD` in `.env` |
| StarRocks | http://localhost:8030 | `root` / `STARROCKS_ROOT_PASSWORD` in `.env` |
| Spark master | http://localhost:8085 | none |
| RustFS console | http://localhost:9001 | `rustfsadmin` / `RUSTFS_SECRET_KEY` in `.env` |
| DataHub (when switched on) | http://localhost:9002 | `datahub` / `DATAHUB_ADMIN_PASSWORD` in `.env` |

`make passwords` prints every login. Query the lakehouse with `make sql` (Spark) or `make serve-sql` (StarRocks); the source database is on `localhost:5434` (`make psql-prod`).

`make init`, which `make up` runs first, creates `.env` from [.env.example](.env.example) with generated secrets. On an existing `.env` it changes nothing, but adds any setting that `.env.example` has gained since, with a generated value where it is a secret.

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
| 0 | `make build` | Nothing yet. Creates `.env` if it is missing and builds the Spark, Kyuubi and Airflow images. Needed on a new machine, after deleting the images, or after editing [docker/Dockerfile](docker/Dockerfile). | |
| 1 | `docker compose up -d --wait postgres-meta` | The metadata database of Polaris, Airflow and DataHub | |
| 2 | `docker compose up -d --wait postgres-prod` | The source database. On a new install it generates the marketplace first and returns when all of it is loaded, after about 4 minutes. | `make psql-prod` |
| 3 | `docker compose up -d --wait rustfs` | Object storage | Open the console, http://localhost:9001 |
| 4 | `docker compose up -d --wait polaris polaris-setup` | The catalog. `rustfs-setup` and `polaris-bootstrap` run first; `polaris-setup` runs once Polaris is up. | |
| 5 | `docker compose up -d --wait spark-master` | The Spark master | Open http://localhost:8085 |
| 6 | `docker compose up -d --wait spark-worker` | The Spark worker | See the worker listed on the master's page |
| 7 | `docker compose up -d --wait kyuubi` | The SQL endpoint | `make sql` |
| 8 | `docker compose up -d --wait kafka` | The Kafka broker | `make kafka-topics` |
| 9 | `docker compose up -d --wait kafka-connect` | Kafka Connect with Debezium | `make connector`, then `make cdc-status` |
| 10 | `docker compose up -d --wait airflow-apiserver` | Airflow's UI and API. `airflow-init` runs first. | Open http://localhost:8080 |
| 11 | `docker compose up -d --wait airflow-dag-processor` | The process that reads the DAG files | See the six DAGs in the UI |
| 12 | `docker compose up -d --wait airflow-scheduler` | The scheduler, which also runs the tasks | |
| 13 | `docker compose up -d --wait starrocks starrocks-setup` | StarRocks, then its catalog and users | `make serve-sql` |
| 14 | `docker compose up -d --wait insights` | The merchant dashboard. Built from [apps/insights](apps/insights) on the first start. | Open http://localhost:8090 |
| 15 | `make dags` | Nothing new. Unpauses the DAGs so the pipelines run. | Watch the runs in Airflow |

Notes on the steps:

- **Step 9.** `make connector` registers the Debezium connector and needs step 7. If you skip it, the first run of `ingest_marketplace_cdc` registers it. Debezium captures changes from that moment on; a table's existing rows are loaded by the first run of that DAG.
- **Step 13.** StarRocks takes about half a minute to turn healthy. The dashboard answers once `transform_gold` has built the serving tables.
- **Step 15.** Airflow remembers which DAGs are unpaused, so this is needed only on a new install or after `make clean`. Running it again does no harm.
- **Groups.** Steps 1 to 7 are the core. Steps 8 and 9 are the `cdc` group, 10 to 12 `airflow`, 13 and 14 `starrocks`, the same names as in `COMPOSE_PROFILES`. `datahub` (`opensearch`, `datahub-gms`, `datahub-frontend`) and `traffic` are left out on purpose for now.
- **Stopping one service.** `docker compose stop <service>` stops it and keeps its data. Its command above starts it again.

## The merchant dashboard

http://localhost:8090 is the page a seller would open in their seller centre to see how their shop is doing. There is no login in this demo: a picker stands in for it, and searches the 5,992 shops by name or id.

### What it shows

| Section | What it shows |
|---|---|
| Header | The shop's name, type (standard, preferred or mall), market and currency, rating, followers, active products, the month it joined, penalty points this quarter, and the day the figures run to |
| Tiles | Sales and orders today, over the last 7 days and over the last 30, each with the change against the period before |
| Sales | A daily trend of sales and orders, with totals and the change against the previous period of the same length |
| Top products | Units, sales, views and visitors per product |
| Traffic | The funnel from visits to add-to-carts to orders, and the conversion rate |
| Advertising | Spend, clicks, orders and sales from ads, by kind of campaign, and the return on ad spend |
| Operations | Late shipment rate, non-fulfilment rate and chat response rate against the marketplace's thresholds (under 10%, under 5%, over 80%) |
| Stock alerts | Variants that are out of stock or running low, with how many days of sales the stock covers |
| Wallet | The balance, money still in escrow, ad credit left, and the money in and out per day |
| Ratings | Stars per product, and how many reviews the seller answered |

**Period.** The sections that cover a period open on the **last 7 days**. The buttons switch to 30 or 90 days, and the From and To dates choose any range of up to 366 days. Ranges run up to the shop's "today", which is the newest day the serving tables hold for its market, not the clock: a dashboard read a few hours after the last pipeline run still shows whole days. A change against the previous period is left blank when that period starts before the history does.

Every figure is in the shop's own currency. Sales never include cancelled orders. A small line at the foot of the page shows how many questions the page asked and how long each took.

### How a question is answered

The page asks the API, never the engine. The API ([apps/insights/app](apps/insights/app)) knows a fixed set of questions about one shop or buyer, takes the shop from the address, checks every parameter, and sends StarRocks one statement on one table of `lakehouse.serving` with the shop's id and literal dates. No statement joins another table:

- What "today" is for each market comes from `serving.data_status`, which the API reads once a minute and keeps in memory.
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
| `GET /api/buyers/{user_id}/overview`, `/monthly-spend`, `/categories` | `months` (1 to 36), `limit` |
| `GET /healthz` | 200 when StarRocks answers within 3 seconds |

Every answer carries a `Server-Timing` header with the time spent in the engine and in all. An unknown shop is a 404, a bad parameter a 422. The interactive API description is at http://localhost:8090/docs. More in [apps/insights/README.md](apps/insights/README.md).

### How fast it is

Measured on 2026-11-29 on the development machine (16 GB, 12 GB for Docker), with the marketplace at full size and the pipelines paused. `make loadtest` simulates sellers opening the dashboard: each simulated seller picks a shop, busy shops more often, and asks the dashboard's nine questions in turn, as fast as the answers come back. 20 seconds per level after 5 seconds of warm-up; no errors at any level.

| Sellers at once | Straight to StarRocks: questions per second | median | 95th percentile | Through the API: questions per second | median | 95th percentile |
|---|---|---|---|---|---|---|
| 1 | 41 | 22 ms | 36 ms | 46 | 21 ms | 28 ms |
| 10 | 277 | 31 ms | 70 ms | 319 | 28 ms | 55 ms |
| 25 | 362 | 60 ms | 130 ms | 278 | 78 ms | 184 ms |
| 50 | 297 | 152 ms | 314 ms | 256 | 177 ms | 372 ms |
| 100 | 190 | 396 ms | 1,347 ms | 215 | 422 ms | 915 ms |

So on this laptop StarRocks answers about 300 to 360 dashboard questions a second, which is 35 to 40 complete page loads a second, with most answers well under a tenth of a second up to about 25 sellers at once. Beyond that it is saturated: answers wait for one another and throughput falls. The load-test client never used more than 4% of a core, so the engine was the limit.

What these numbers do not cover:

- **The pipelines running at the same time.** StarRocks shares the laptop's CPUs with Spark. An earlier measurement on the old data, with ingestion, maintenance and dbt all running, gave about 52 small queries a second at about a second each, a tenth of the quiet figure. Measured on the marketplace's tables, it has not been.
- **Sizing.** StarRocks runs here in one container capped at 3 GB, a 768 MB frontend heap and a 1.5 GB backend. On real servers it would have several backends; nothing here says how it scales.

To measure again: `make loadtest` (straight to StarRocks) or `make loadtest MODE=http` (through the API), with `LEVELS=1,10,25,50,100` and `DURATION=30` to change the defaults. Results are printed and written to `apps/insights/loadtest/results/`.

## Querying

### Spark, for anything

`make sql` opens a prompt on the SQL endpoint. Any JDBC client works too: in DBeaver, create an **Apache Spark** (or Apache Hive) connection to host `localhost`, port `10000`, any username, empty password (`jdbc:hive2://localhost:10000`). The tree shows the namespaces `bronze`, `silver`, `gold`, `marts` and `serving`, with every table, its columns and the table's description.

```sql
SELECT market_code, date_day, orders, gmv_usd, cancellation_rate, cod_share, revenue_usd
FROM marts.kpi_daily
WHERE date_day >= DATE_SUB(CURRENT_DATE(), 7)
ORDER BY market_code, date_day;

SELECT month_start, orders, buyers, selling_shops, gmv_usd, revenue_usd, take_rate
FROM marts.executive_summary_monthly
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

### StarRocks, for quick reads of gold, marts and serving

`make serve-sql` opens a prompt on StarRocks as the read-only user `app`. Any MySQL client or driver works: host `127.0.0.1`, port `9030`, user `app`, password `STARROCKS_APP_PASSWORD` from `.env`. Tables are named `lakehouse.<namespace>.<table>`.

```sql
SELECT shop_id, shop_name, market_code, sales_7d, orders_7d, rating_average
FROM lakehouse.serving.shop_overview
ORDER BY sales_7d DESC
LIMIT 10;

SELECT order_date, orders, sales_amount, average_order_value
FROM lakehouse.serving.shop_sales_daily
WHERE shop_id = 113 AND order_date >= '2026-11-01'
ORDER BY order_date;
```

StarRocks sees only `gold`, `marts` and `serving`. It lists the names of the other namespaces, but Polaris refuses to open anything in them, and StarRocks refuses any write from `app`.

### The source database

`make psql-prod`, or a PostgreSQL client on `localhost:5434`, database `marketplace`; `make passwords` prints the login.

## Monitoring

There is no single dashboard. Each tool shows its own part:

| To see | Go to |
|---|---|
| Pipeline runs, task logs, retries | Airflow, http://localhost:8080 |
| Spark jobs and SQL queries | Spark master, http://localhost:8085. Queries from dbt and SQL clients: http://localhost:4040, while the SQL endpoint's Spark application is running |
| StarRocks queries, sessions and settings | http://localhost:8030 |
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
| `ingest_marketplace_cdc` | Every 10 minutes | Checks the Debezium connector, then the 12 CDC tables: Kafka → bronze → silver |
| `transform_gold` | After both ingestion DAGs have refreshed silver (hourly in practice) | dbt models and tests for gold, the hourly marts and serving: 95 models, 124 tasks. Cosmos renders each model, with its tests, as its own task, so one can fail, be read and be retried on its own |
| `transform_marts_daily` | Nightly, 20:00 UTC, after midnight in all six markets | dbt models and tests for the 26 marts tagged `daily` |
| `catalog_datahub` | After `transform_gold`, when DataHub is switched on | Loads the glossary, the organisation, metadata, ownership and lineage into DataHub |
| `maintain_lakehouse` | Nightly, 02:00 UTC | Compacts small files, expires old snapshots, removes unreferenced files |

All Spark and dbt tasks share an Airflow pool with one slot, so heavy work never overlaps, and the Spark worker has memory for one executor at a time. dbt tasks rank ahead of ingestion tasks waiting for the slot, so a dbt run goes through in one piece.

**Measured at full size**, on the first load after a new install, with the pipelines starting together:

| Run | Time |
|---|---|
| `ingest_marketplace_batch` | 7.0 minutes: bronze 2.6, silver 2.9 |
| `ingest_marketplace_cdc` | 13.3 minutes, the existing rows read straight from the source |
| `maintain_lakehouse` | 3.8 minutes |
| `transform_gold` | 36 minutes. The slowest models: `fct_parcel_scans` 2.6 minutes, `fct_order_status_changes` 2.6, `fct_order_items` 1.8, `buyer_overview` 1.3, `fct_orders` 1.2 |

Routine runs, once the first load is done, have not been timed at full size. At 5% size the whole dbt project, all 121 models and 480 tests, builds in 8.5 minutes.

Tables refresh at different speeds, so gold can briefly hold an order whose user, shop, product or voucher has not arrived yet (orders come by CDC within minutes, the others with the hourly batch). The dbt checks that compare such a fact with its dimension therefore warn instead of failing; the gap closes on the next batch load.

**What keeps a refresh cheap:**

- The silver build remembers the last bronze snapshot it read and reads only what was appended after it.
- Large silver tables are partitioned by day or month, so a merge rewrites the files of the few days it touches.
- Gold, marts and serving are rebuilt in full every run, laid out as described under [How the tables are laid out](#how-the-tables-are-laid-out). Turning the largest facts into incremental models again is the obvious next step if the hourly run gets too long.

## Ingestion

[ingestion/sources.yml](ingestion/sources.yml) lists every ingested table and its method. Both methods, the silver build, the Debezium connector and the DAGs read this file.

| | Batch (default) | CDC |
|---|---|---|
| How | Reads rows changed since the last run, by `watermark_column` | Reads the database's change log through Debezium |
| Freshness | The DAG schedule (hourly) | The DAG schedule (10 minutes) |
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

Add a `.sql` file under [dbt/models](dbt/models), in `gold`, `marts` or `serving`, and describe it in the folder's `.yml` file: a description for the model and every column, and its tests. A composite key is tested with `unique_combination` ([dbt/tests/generic](dbt/tests/generic)). End the model with an `ORDER BY`, and give a fact of more than about a million rows `{{ config(partition_by=['months(<date>)']) }}`. A new source table also needs a staging model in [dbt/models/staging/marketplace](dbt/models/staging/marketplace) and an entry in its `_marketplace__sources.yml`. Try it with `make run-dbt`. The model appears as a new task in `transform_gold`, or in `transform_marts_daily` if tagged `daily`, within a minute or two; nothing in the DAG needs editing.

A serving table is a contract with the insights app: change its columns only together with [apps/insights/app/queries.py](apps/insights/app/queries.py).

SQL in this repository is written with keywords, types and function names in upper case, names in lower case, and one space between tokens.

### Run a step by hand

`make run-batch`, `make run-cdc`, `make run-silver`, `make run-dbt` and `make run-maintenance` run the same code the DAGs run. `make run-dbt` builds every model, the daily marts included. Every ingestion step is safe to repeat: a second run adds nothing.

## Catalog

DataHub is switched off (`datahub` is not in `COMPOSE_PROFILES`, and `DATAHUB_LINEAGE_ENABLED=false` in `.env`, which also takes `catalog_datahub` off its schedule). Everything it would load is defined in this repository: the glossary and the organisation in [datahub/metadata](datahub/metadata), what each recipe reads in [datahub/recipes](datahub/recipes), and the lineage from source to silver in [datahub/enrich_catalog.py](datahub/enrich_catalog.py). Those files still describe the old shop and need rewriting for the marketplace before DataHub is switched back on. The descriptions of the source tables and of every dbt model and column are already current, and DataHub would read them as they are.

To switch it on: add `datahub` to `COMPOSE_PROFILES`, set `DATAHUB_LINEAGE_ENABLED=true`, run `make up`. It takes about 2.5 GB more memory.

## Operations

**Memory.** Measured during the first load at full size, sampled every 20 seconds, with StarRocks and the dashboard running and DataHub off: the containers held about 7.1 GB between runs and 8.9 GB at most, the VM never had less than 2.3 GB free, and swap was all but full at the worst moment. Nothing was killed. That is close to the edge: the Spark worker runs one executor at a time (`SPARK_WORKER_MEMORY` in `.env`), StarRocks is capped at 3 GB, and DataHub would not fit beside the rest. `make mem` shows use per container.

**When Docker runs out of memory.** No container limit protects the total. When all of Docker's memory is in use and its 1 GB of swap is full, Linux ends the largest process, which here is usually the Spark application behind the SQL endpoint: calls from a SQL client hang and fail for about two minutes, and a dbt task under way is retried. To check whether it happened:

```bash
docker run --rm --privileged --pid=host alpine dmesg | grep "Out of memory"
```

The Spark worker, Kyuubi, StarRocks and Airflow containers set `MALLOC_ARENA_MAX=2` to hold down what their processes use outside the heap. If it still happens, give Docker more memory or swap (Settings → Resources), or stop the `starrocks` group while you are not using the dashboard.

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

**Retention.** Bronze and silver keep 7 days of snapshots, so time travel reaches back 7 days there. Gold, marts and serving keep 1 day: they are rebuilt in full every run and can always be rebuilt from silver. Change this in [airflow/dags/maintenance.py](airflow/dags/maintenance.py) by passing `--snapshot-retention-days` or `--retention-overrides`.

**Rebuilding silver.** `make run-silver ARGS=--full-refresh` rebuilds silver from bronze. Add `--tables orders,payments` to `ARGS` to rebuild only some.

**StarRocks.** Its settings are applied at every start by [starrocks/start.sh](starrocks/start.sh): the sizes of its two processes, background statistics switched off (it would otherwise analyse every table again each time dbt rebuilds it, and compete with the dashboard for the CPU), and the root password. The image's own start-up logs in as root, without a password the first time and with one afterwards, so `start.sh` leaves a marker in the `starrocks-meta` volume once the password is set. Deleting that volume starts StarRocks from nothing, and `starrocks-setup` sets it up again. The catalog is defined by [starrocks/setup.sh](starrocks/setup.sh), which also switches off the report StarRocks would otherwise send Polaris after every query.

**Upgrading.** Image versions are in `.env`. Library versions (Iceberg jars, dbt, the DataHub client) are in [docker/Dockerfile](docker/Dockerfile); run `make build` after changing them. Spark is held at 4.1 because Iceberg 1.12 publishes no runtime for a newer Spark.

## Current state and known gaps

The marketplace replaced the original single shop on 2026-11-28. The design, the decisions and the build record are in [PLAN.md](PLAN.md), section 12. This is where things stand:

| | State |
|---|---|
| Source, ingestion, gold, marts, serving | Built and loaded at full size. All 480 dbt tests passed at 5% size; at full size one model, `buyer_overview`, failed once in the first scheduled run and has not been looked into |
| Merchant dashboard | Working on the full-size serving tables, measured as above. The date range was added last: its API is tested, the page has been fixed for a browser that kept an old copy of the script, but it has not been tried in a browser since. Hard-refresh the page once (Cmd+Shift+R) |
| CDC | Repaired after the slot was lost during the first full-size load, and the heartbeat now keeps the slot moving. The connector and the slot are healthy, but a full run of `ingest_marketplace_cdc` through Airflow has not been confirmed since |
| Traffic simulator | **Not rewritten.** [scripts/traffic.sql](scripts/traffic.sql) belongs to the old shop and fails on these tables, so `traffic` is off and the source does not change after it is generated. Until it is rewritten, CDC and the incremental batch loads have nothing new to carry |
| DataHub | Off; its metadata describes the old shop |
| Access control for the marketplace's own people | Designed (Apache Ranger with Kyuubi's Spark plugin, [PLAN.md](PLAN.md) section 11), not built |
| Kyuubi in front of StarRocks for internal SQL users | Not built |
| Routine run times at full size, and the dashboard while the pipelines run | Not measured |

## Security

This setup is for one machine. Before putting it on a shared server, note what is missing. [PRODUCTION.md](PRODUCTION.md) describes what changes for production, component by component.

- Every port is bound to `127.0.0.1`. `HOST_BIND` in `.env` controls this.
- There is no TLS between services.
- The Spark SQL endpoint has no authentication, and DataHub's backend API accepts calls without a token.
- **The merchant dashboard has no login.** Anyone who reaches it can open any shop. What it does have: the browser only talks to the API, the API only asks a fixed set of questions about the shop in the address, with every parameter checked and bound, and it logs in to StarRocks as `app`, which can only read.
- **StarRocks** reads the catalog as `svc_serving`, which Polaris lets open the `gold`, `marts` and `serving` namespaces and nothing else, and reads files with the short-lived credentials Polaris hands out per table. It holds no storage key.
- Secrets are in `.env` and are passed to containers as environment variables.
- Polaris uses the RustFS admin keys to issue short-lived credentials. Spark, dbt, StarRocks and DataHub never hold storage keys; they authenticate to Polaris with their own accounts.
- Columns with personal data (users' email, name and phone, addresses) are described as such, but nothing masks or restricts them yet.
- There are no backups.

## Repository layout

```
Makefile              every command this README uses; `make help` lists them
.env.example          versions, ports and sizes; `make init` copies it to .env and adds secrets
docker-compose.yml    includes compose/*.yml
compose/              services, one file per area
docker/               Spark, Kyuubi and Airflow images
postgres/prod/init/   the marketplace: schema, seed and accounts of the source database
postgres/prod/checks.sql  118 consistency checks on the generated data
postgres/meta/init/   databases of Polaris, Airflow and DataHub
polaris/              catalog, namespaces, roles and service accounts
ingestion/            sources.yml and the Debezium connector config
spark/jobs/           batch ingest, CDC ingest, silver build, maintenance
spark/conf/           Spark settings shared by the cluster and Airflow
kyuubi/conf/          settings of the SQL endpoint
starrocks/            how StarRocks starts, and its catalog and users
apps/insights/        the merchant dashboard, its API, and the load test
airflow/dags/         the six DAGs
dbt/                  staging, gold, marts and serving models, their descriptions and tests
datahub/              DataHub's recipes, metadata and enrichment (still the old shop's)
scripts/              .env generator, traffic simulator (still the old shop's), Kafka topic viewer
PLAN.md               the design, the decisions behind it and what was measured
PRODUCTION.md         what changes to run it in production
```
