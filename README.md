# E2E Data Platform

An open lakehouse that runs on one machine with Docker Compose. It ingests a Postgres source system by incremental batch and by CDC, builds bronze, silver and gold layers as Iceberg tables, and catalogs everything with definitions, owners and lineage.

The source is a simulated online retailer of medium size: 27 tables, about a million orders a year, and a simulator that keeps the shop trading while the platform runs.

**Contents:** [Architecture](#architecture) · [The data](#the-data) · [Requirements](#requirements) · [Quick start](#quick-start) · [Starting everything again](#starting-everything-again) · [Monitoring](#monitoring) · [Pipelines](#pipelines) · [Ingestion](#ingestion) · [Catalog](#catalog) · [Operations](#operations) · [Security](#security) · [Repository layout](#repository-layout)

## Architecture

Three pictures: how data moves, how the runs trigger each other, and what feeds the catalog. After them, the services that run and what each component does.

### Data flow

```
        traffic   stands in for the application, writes every 15 seconds
           │
           ▼
 ┌───────────────────┐
 │   postgres-prod   │   SOURCE   the shop's operational database, 27 tables
 └────┬─────────┬────┘
      │         │   write-ahead log: every insert, update and delete
      │         ▼
      │    ┌──────────┐      ┌─────────┐
      │    │ Debezium │─────►│  Kafka  │   CDC   11 tables, one topic each
      │    └──────────┘      └────┬────┘
      │  BATCH   16 tables        │                               dbt, SQL clients
      │  JDBC: rows changed       │  change events that arrived          │
      │  since the last run       │  since the last run                  │  SQL (JDBC)
      ▼                           ▼                                      ▼
 ┌─ COMPUTE ────────────────────────────────────────────────────────────────────────┐
 │  Spark cluster (spark-master, spark-worker), the only engine. It runs:           │
 │                                                                                  │
 │  Spark jobs   batch ingest, CDC ingest, silver build, table maintenance          │
 │  Kyuubi       SQL endpoint (JDBC): the models of dbt, the queries of SQL clients │
 │                                                                                  │
 └────────────────────────────────────────┬─────────────────────────────────────────┘
                                          │  reads and writes tables
                                          ▼
 ┌─ LAKEHOUSE ──────────────────────────────────────────────────────────────────────┐
 │  Iceberg tables in four layers                                                   │
 │                                                                                  │
 │             Spark                   dbt                   dbt                    │
 │  BRONZE ─────────────►  SILVER ─────────────►  GOLD ─────────────►  MARTS        │
 │  27 tables              27 tables              21 tables            19 tables    │
 │                                                                                  │
 │  Polaris   catalog: finds each table, controls access, issues storage keys       │
 │  RustFS    object storage (S3 API): the tables' data and metadata files          │
 └──────────────────────────────────────────────────────────────────────────────────┘

 ┌─ ORCHESTRATION ──────────┐ ┌─ CATALOG ───────────────┐ ┌─ PLATFORM STATE ────────┐
 │  Airflow                 │ │  DataHub                │ │  postgres-meta          │
 │  schedules and runs      │ │  metadata and lineage   │ │  databases of Polaris,  │
 │  every step above        │ │  of everything above    │ │  Airflow and DataHub    │
 └──────────────────────────┘ └─────────────────────────┘ └─────────────────────────┘
```

Data moves from top to bottom. Each source table takes one of two routes into the lakehouse, chosen per table in [ingestion/sources.yml](ingestion/sources.yml):

- **Batch.** A Spark job reads the rows changed since its last run straight from the source database.
- **CDC.** Debezium publishes every change to Kafka as it happens, and a Spark job loads what has arrived. The rows a table already holds are not sent through Kafka: the first run reads them straight from the source, in parallel.

From bronze onwards both routes are the same.

| Layer | Namespace | Built by | Contents |
|---|---|---|---|
| Bronze | `bronze` | Spark | Raw and append-only. Batch tables hold each row version once. CDC tables (`*_cdc`) hold the raw change events. 27 tables. |
| Silver | `silver` | Spark | One row per primary key, typed. Rows deleted at the source are kept with `_is_deleted = true`. 27 tables. |
| Gold | `gold` | dbt | 8 dimensions and 13 facts. |
| Marts | `marts` | dbt | 19 datasets, each shaped for one team or question. |

dbt and SQL clients never touch the files. They send SQL to Kyuubi, which runs it on the same Spark cluster.

### How a refresh runs

```
   every 10 minutes                           every hour
 ┌─ ingest_shop_cdc ──────────────────┐     ┌─ ingest_shop_batch ────────────────┐
 │  connector   Debezium is capturing │     │  bronze      source → bronze       │
 │  bronze      Kafka → bronze        │     │  silver      bronze → silver       │
 │  silver      bronze → silver       │     │                                    │
 └──────────────────┬─────────────────┘     └──────────────────┬─────────────────┘
                    │  CDC tables fresh                        │  batch tables fresh
                    └─────────────────────┬────────────────────┘
                                          │  once both have happened
                                          ▼
                  ┌─ transform_gold ───────────────────────────────┐
                  │  dbt         builds and tests the 40 models    │
                  │  dbt_docs    hands the results to the catalog  │
                  └───────────────────────┬────────────────────────┘
                                          │  gold fresh
                                          ▼
                  ┌─ catalog_datahub ──────────────────────────────┐
                  │  organisation, glossary, source_database,      │
                  │  kafka_topics, lakehouse, dbt, enrichment      │
                  └────────────────────────────────────────────────┘

   every night, 02:00 UTC
 ┌─ maintain_lakehouse ───────────────┐
 │  maintain_tables                   │     Every Spark and dbt task takes the one
 │  compacts small files, expires old │     slot of the pool `spark` in turn.
 │  snapshots, removes orphan files   │
 └────────────────────────────────────┘
```

Airflow has five DAGs. The two ingestion DAGs run on a clock. The next two run on events: `transform_gold` starts once both ingestion DAGs have refreshed silver since its last run, which in practice is once an hour, after the batch load, and `catalog_datahub` starts when `transform_gold` has finished. `maintain_lakehouse` runs on its own every night. Schedules, timings and what keeps a run cheap are under [Pipelines](#pipelines).

### What feeds the catalog

```
 ┌─ READ FROM ──────────────────────────────────────────┐
 │  postgres-prod    tables, columns, keys, comments    │
 │  Kafka            the CDC topics                     │       ┌─ DataHub ──────────┐
 │  Polaris          lakehouse tables and statistics    │       │  datahub-gms       │
 │  dbt              models, tests, results, lineage    │──────►│  opensearch        │
 │  this repository  glossary, domains, teams, tags,    │       │  datahub-frontend  │
 │                   owners, lineage from source to     │       └────────────────────┘
 │                   silver, how tables join            │
 └──────────────────────────────────────────────────────┘
```

DataHub holds no business data, only descriptions of it. The `catalog_datahub` DAG reads each system for what exists there, and this repository for what it means, who owns it and how it connects. `datahub-gms` stores the result in the `datahub` database of `postgres-meta` and indexes it in OpenSearch for search and lineage. What is defined in which file is under [Catalog](#catalog).

### Services

Sixteen services run all the time. The core always runs. The other four groups are optional and are chosen by `COMPOSE_PROFILES` in `.env`. The definitions are in [compose/](compose/), one file per area: `storage.yml`, `lakehouse.yml`, `streaming.yml`, `airflow.yml` and `datahub.yml`.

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
| `datahub` | `opensearch` | | 1.25 GB | Volume `opensearch-data` |
| | `datahub-gms` | 8088 (API) | 2 GB | `postgres-meta` and OpenSearch |
| | `datahub-frontend` | 9002 (UI) | 768 MB | Nothing |
| `traffic` | `traffic` | | 64 MB | Nothing |

`kafka` also starts with the `datahub` group, because DataHub sends its internal events through it. The memory limits add up to about 19 GB, more than Docker has: each one stops a single service from growing without bound, and none of them protects the total. See **Memory** under [Operations](#operations).

### What each component does

"Runs as" gives the Compose service names, which are the names to use with `make logs s=<service>` and `docker compose`.

| Component | Version | Runs as | What it does here |
|---|---|---|---|
| PostgreSQL (source) | 18 | `postgres-prod`, `traffic` | The shop's operational database, which the platform ingests. Logical replication is switched on so that Debezium can read its change log. `traffic` stands in for the application and writes to it every 15 seconds. |
| Debezium | 3.7.1 | `kafka-connect` | Reads the source's write-ahead log and publishes every insert, update and delete on the CDC tables to Kafka, one topic per table. It is a connector inside a Kafka Connect worker. |
| Apache Kafka | 4.2.2 | `kafka` | Keeps the change events until the CDC job loads them. There is one broker, and DataHub sends its internal events through it too. |
| Apache Spark | 4.1.4 | `spark-master`, `spark-worker` | The only processing engine. The master hands out work and the worker runs it. It runs the ingestion, silver and maintenance jobs that Airflow submits, and every query that arrives through Kyuubi. |
| Apache Kyuubi | 1.12.0 | `kyuubi` | The SQL endpoint (JDBC, `localhost:10000`). dbt and SQL clients connect to it, and it runs their queries on Spark. Clients can browse the lakehouse tables through it. |
| Apache Iceberg | 1.12.0 | a library inside Spark | The table format. A table is a set of data files plus metadata that records every snapshot of it. That is what gives the lakehouse transactions, `MERGE`, schema changes and time travel. |
| Apache Polaris | 1.9.0 | `polaris` | The Iceberg REST catalog. It records which tables exist and where each one's current metadata is, decides who may read or write, and hands engines short-lived storage credentials. |
| RustFS | 1.0.6 | `rustfs` | Object storage with an S3 API. It holds every lakehouse file, data and metadata, in the bucket `lakehouse`. |
| dbt | core 1.12.7, spark 1.11.1 | inside Airflow tasks | Builds the gold and marts tables from silver as SQL models, and tests them. It sends its SQL through Kyuubi. |
| Cosmos | 1.16.0 | inside Airflow | Turns the dbt project into Airflow tasks: one per model, which builds it and runs its tests, and one per test that compares two models. |
| Apache Airflow | 3.4.0 | `airflow-apiserver`, `airflow-scheduler`, `airflow-dag-processor` | Orchestration. The scheduler starts the DAG runs and runs their tasks itself, so Spark drivers and dbt run in its container. The API server serves the UI. The DAG processor reads the DAG files. |
| DataHub | 1.9.1 | `datahub-gms`, `datahub-frontend`, `opensearch` | The catalog: every table and column with its definition, owner and business area, a glossary of terms and metrics, test results, and lineage from a source column to a mart column. `datahub-gms` is the backend, `datahub-frontend` the UI, and OpenSearch (2.19.3) its search and lineage index. Airflow loads it after each dbt run. |
| PostgreSQL (metadata) | 18 | `postgres-meta` | The platform's own state, in three databases: `polaris`, `airflow` and `datahub`. It holds no business data. |

Five more containers run at every start, do one setup task and exit:

| Container | Sets up |
|---|---|
| `rustfs-setup` | The `lakehouse` bucket in RustFS |
| `polaris-bootstrap` | Polaris's realm and root account |
| `polaris-setup` | The catalog, its namespaces (`bronze`, `silver`, `gold`, `marts`, `default`), the roles and the two service accounts |
| `airflow-init` | Airflow's database, the admin user and the `spark` pool |
| `datahub-system-update` | DataHub's tables, Kafka topics and search indices |

## The data

### The shop

The source database is generated on first start by the scripts in [postgres/prod/init](postgres/prod/init): about a million orders over the last 12 months, with a customer base and catalogue to match and everything that follows from an order. Volume grows through the year and has a weekly pattern and peak days. The data is internally consistent: order totals equal their lines, stock on hand equals the sum of the stock ledger, and no order precedes its customer.

| Area | Tables | Rows | Ingested by |
|---|---|---|---|
| Reference | `countries`, `categories`, `brands`, `warehouses`, `carriers` | under 1,000 | batch, full reload |
| Catalogue | `suppliers`, `products`, `product_price_history` | 8,000 products | batch, incremental |
| Customers | `customers`, `customer_addresses` | 300,000 customers | batch, incremental |
| Marketing | `promotions` | 150 | batch, incremental |
| Sales | `carts`, `cart_items`, `orders`, `order_items`, `order_status_history`, `payments`, `refunds` | 1.0 million orders, 2.4 million lines, 3.9 million status changes | CDC |
| Fulfilment | `shipments`, `returns`, `return_items` | 1.0 million shipments, 77,000 returns | CDC |
| Inventory and procurement | `inventory_levels`, `inventory_movements`, `purchase_orders`, `purchase_order_items` | 2.8 million stock movements | CDC for stock levels, batch for the rest |
| Service | `product_reviews`, `support_tickets` | 119,000 reviews, 63,000 tickets | batch, incremental |

That is 14.8 million rows and about 2 GB in Postgres. `SEED_SCALE` in `.env` sets the size: `1` is the above, `0.05` a twentieth of it. It is read only when the `postgres-prod` volume is created.

The `traffic` service then keeps the shop trading. Every 15 seconds carts fill up, some are checked out, orders are paid, shipped and delivered, a few are cancelled or returned, stock goes out and is bought again, and now and then a customer, a product or a price changes. `make traffic` shows what it is doing; `make traffic-stop` and `make traffic-start` pause and resume it.

### Gold and marts

Gold is a dimensional model. Every model and column is described in [dbt/models/gold/_gold__models.yml](dbt/models/gold/_gold__models.yml) and in DataHub.

| | Models |
|---|---|
| Dimensions | `dim_dates`, `dim_customers`, `dim_products`, `dim_categories`, `dim_suppliers`, `dim_warehouses`, `dim_carriers`, `dim_promotions` |
| Facts | `fct_orders`, `fct_order_items`, `fct_payments`, `fct_refunds`, `fct_shipments`, `fct_returns`, `fct_carts`, `fct_inventory_levels`, `fct_inventory_movements`, `fct_purchase_order_items`, `fct_product_price_changes`, `fct_product_reviews`, `fct_support_tickets` |

Marts are described in [dbt/models/marts/_marts__models.yml](dbt/models/marts/_marts__models.yml).

| For | Marts |
|---|---|
| Sales | `daily_sales`, `monthly_sales`, `category_performance`, `product_performance` |
| Customers | `customer_360`, `customer_cohort_retention`, `customer_rfm_segments` |
| Marketing | `promotion_performance`, `cart_conversion_daily` |
| Fulfilment | `fulfilment_daily`, `carrier_scorecard`, `returns_by_reason` |
| Inventory and procurement | `inventory_health`, `supplier_scorecard` |
| Finance | `revenue_and_margin_daily`, `payment_reconciliation`, `kpi_daily` |
| Service | `support_overview_weekly`, `product_ratings` |

## Requirements

- Docker Desktop with **12 GB of memory** (Settings → Resources). The full stack needs nearly all of it. **Memory** under [Operations](#operations) says what that means in practice and how to run with less.
- About 15 GB of disk for images and about 7 GB for data.
- `make`.

## Quick start

```bash
make up      # creates .env with generated secrets, builds images, starts everything
make dags    # unpauses the DAGs; the pipelines then run on their own
make urls    # lists the UIs
```

The first `make up` builds three images (Spark, Kyuubi and Airflow) and takes several minutes. After that, a start takes about 90 seconds, or about 3 minutes on a new install, where the source database also generates its data. 

After `make dags` the first load takes about 22 minutes on a new install. The two ingestion DAGs read every existing row from the source and build bronze and silver (about 7 minutes), `transform_gold` builds gold and marts (about 12), and `catalog_datahub` loads DataHub (about 3). The gold tables exist only after that.

| UI | Address | Login |
|---|---|---|
| Airflow | http://localhost:8080 | `admin` / `AIRFLOW_ADMIN_PASSWORD` in `.env` |
| DataHub | http://localhost:9002 | `datahub` / `DATAHUB_ADMIN_PASSWORD` in `.env` |
| RustFS console | http://localhost:9001 | `rustfsadmin` / `RUSTFS_SECRET_KEY` in `.env` |
| Spark master | http://localhost:8085 | none |

Query the lakehouse with `make sql`, or connect any JDBC client to `jdbc:hive2://localhost:10000`. The source database is on `localhost:5434` (`make psql-prod`).

## Starting everything again

All data is kept in Docker volumes, so `make down` loses nothing. To bring the whole platform back:

```bash
make up      # starts every service in dependency order
make ps      # each service should read "healthy"; traffic has no health check and reads "Up"
```

After a reboot or a Docker Desktop restart, Docker starts the services again by itself, because they are set to `restart: unless-stopped`. Run `make ps` to check, and `make up` to start anything that is missing. `make up` is safe to run at any time.

### One service at a time

To bring the platform up step by step, run these from the repository root, in this order. Each command returns once its service is healthy. A service's dependencies start with it, so you can also begin at a later row.

| # | Command | What it starts | Then you can |
|---|---|---|---|
| 0 | `make build` | Nothing yet. Creates `.env` if it is missing and builds the Spark, Kyuubi and Airflow images. Needed on a new machine, after deleting the images, or after editing [docker/Dockerfile](docker/Dockerfile). | |
| 1 | `docker compose up -d --wait postgres-meta` | The metadata database of Polaris, Airflow and DataHub | |
| 2 | `docker compose up -d --wait postgres-prod` | The source database. On a new install it generates the shop first and returns when all of it is loaded, after about a minute. | `make psql-prod` |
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
| 13 | `docker compose up -d --wait opensearch` | DataHub's search index | |
| 14 | `docker compose up -d --wait datahub-gms` | DataHub's backend. `datahub-system-update` runs first. | |
| 15 | `docker compose up -d --wait datahub-frontend` | DataHub's UI | Open http://localhost:9002 |
| 16 | `docker compose up -d --wait traffic` | The simulated shop activity | `make traffic` |
| 17 | `make dags` | Nothing new. Unpauses the five DAGs so the pipelines run. | Watch the runs in Airflow |

Notes on the steps:

- **Step 9.** `make connector` registers the Debezium connector and needs step 7. If you skip it, the first run of `ingest_shop_cdc` registers it. Debezium captures changes from that moment on; a table's existing rows are loaded by the first run of that DAG.
- **Step 17.** Airflow remembers which DAGs are unpaused, so this is needed only on a new install or after `make clean`. Running it again does no harm.
- **Groups.** Steps 1 to 7 are the core. Steps 8 and 9 are the `cdc` group, 10 to 12 `airflow`, 13 to 15 `datahub` and 16 `traffic`, the same names as in `COMPOSE_PROFILES`. DataHub also needs Kafka (step 8). To run without DataHub, skip steps 13 to 15 and see **Memory** under [Operations](#operations).
- **Stopping one service.** `docker compose stop <service>` stops it and keeps its data. Its command above starts it again.

## Monitoring

There is no single dashboard. Each tool shows its own part:

| To see | Go to |
|---|---|
| Pipeline runs, task logs, retries | Airflow, http://localhost:8080 |
| Tables, columns, definitions, owners, the glossary, lineage, dbt test results | DataHub, http://localhost:9002 |
| Spark jobs and SQL queries | Spark master, http://localhost:8085. Queries from dbt and SQL clients: http://localhost:4040, available while the SQL endpoint's Spark application is running |
| Files in the lakehouse | RustFS console, http://localhost:9001 |
| Service health and memory | `make ps`, `make mem`, `make logs s=<service>` |
| CDC: connector state, how far Debezium is behind, topic sizes | `make cdc-status` |
| Kafka topics, and the messages on one | `make kafka-topics`, `make kafka-tail TOPIC=shop.public.orders` |
| Logins | `make passwords` |

Tools on your machine can reach Kafka at `localhost:29092`.

### Querying with DBeaver or another SQL client

Create an **Apache Spark** (or Apache Hive) connection: host `localhost`, port `10000`, any username, empty password. The URL is `jdbc:hive2://localhost:10000`.

The client's tree shows the schemas `bronze`, `silver`, `gold` and `marts` with every table, its columns and their descriptions.

```sql
SELECT * FROM marts.kpi_daily ORDER BY date_day DESC LIMIT 14;
SELECT department_name, category_name, net_revenue, gross_margin_rate, return_rate
FROM marts.category_performance ORDER BY net_revenue DESC LIMIT 10;
SELECT stock_status, COUNT(*) FROM marts.inventory_health GROUP BY stock_status;
SELECT op, COUNT(*) FROM bronze.shop_orders_cdc GROUP BY op;
```

The endpoint is Apache Kyuubi, which runs the queries on the Spark cluster. Three things about it show up in a client:

- **The first query after a quiet spell is slow.** Kyuubi starts its Spark application on the first connection and stops it after 10 minutes without one. Starting it takes half a minute to a minute.
- **A query can wait for the cluster.** Reading a table needs the cluster's one executor. While an ingestion or maintenance job has it, a query waits until that job ends, usually a minute or two. During a dbt run the endpoint holds the executor itself, and a preview or a count on a silver table comes back in 2 to 3 seconds. Browsing the tree needs no executor.
- **The application can restart under you.** It exits when its heap fills, and it is the process Linux ends when Docker runs out of memory (see **Memory** under [Operations](#operations)). The call in progress fails, sometimes after hanging for a minute, and calls keep failing until a new application is up, about a minute later. Reconnect and send the query again.

To look at the source instead, connect a PostgreSQL client to `localhost:5434`, database `shop`; `make passwords` prints the login.

## Pipelines

| DAG | Runs | What it does |
|---|---|---|
| `ingest_shop_batch` | Hourly | The 16 batch tables: source → bronze → silver |
| `ingest_shop_cdc` | Every 10 minutes | Checks the Debezium connector, then the 11 CDC tables: Kafka → bronze → silver |
| `transform_gold` | After both ingestion DAGs have refreshed silver (hourly in practice) | dbt models and tests for gold and marts. Cosmos renders each model, with its tests, as its own task, so one can fail, be read and be retried on its own |
| `catalog_datahub` | After `transform_gold` | Loads the glossary, the organisation, metadata, ownership and lineage into DataHub |
| `maintain_lakehouse` | Nightly, 02:00 UTC | Compacts small files, expires old snapshots, removes unreferenced files |

All Spark and dbt tasks share an Airflow pool with one slot, so heavy work never overlaps, and the Spark worker has memory for one executor at a time.

On the development machine a routine CDC run takes about 2.5 minutes, a batch run about 2, a dbt run 10 to 15 and a catalog load 2 to 3. A dbt run goes through in one piece: its tasks rank ahead of ingestion tasks waiting for the slot, so the CDC run that falls due during it starts when it has finished.

Tables refresh at different speeds, so gold can briefly hold an order whose customer, product or promotion has not arrived yet (orders come by CDC, the others with the hourly batch). The dbt checks that compare such a fact with its dimension therefore warn instead of failing; the gap closes on the next batch load.

**How the large tables stay cheap to refresh.** Three things keep a run's cost tied to what changed, not to the size of the table:

- The silver build remembers the last bronze snapshot it read and reads only what was appended after it.
- Large silver tables are partitioned by day (`partition_by` in `sources.yml`), so a merge rewrites the files of the few days it touches.
- The six largest facts (`fct_orders`, `fct_order_items`, `fct_payments`, `fct_shipments`, `fct_carts`, `fct_inventory_movements`) are incremental dbt models: each run recomputes the rows whose inputs changed, merges them, and removes rows deleted at the source. Dimensions, the other facts and the marts are rebuilt in full.

## Ingestion

[ingestion/sources.yml](ingestion/sources.yml) lists every ingested table and its method. Both methods, the silver build, the Debezium connector and the DAGs read this file.

| | Batch (default) | CDC |
|---|---|---|
| How | Reads rows changed since the last run, by `watermark_column` | Reads the database's change log through Debezium |
| Freshness | The DAG schedule (hourly) | The DAG schedule (10 minutes) |
| Hard deletes | Seen only for tables without a watermark, which are reloaded in full | Captured |
| First load | Reads the whole table, a large one in parallel key ranges | Reads the whole table the same way; Debezium only ever sends changes |
| Use it for | Most tables | Large tables that change often, tables where deletes matter, tables with no reliable `updated_at` |

### Add a batch table

Add it to `sources.yml`. The next run of `ingest_shop_batch` loads it.

```yaml
      wishlists:
        primary_key: [wishlist_id]
        watermark_column: updated_at   # leave out to reload the table in full each run
        partition_by: days(created_at) # only for a large table; see the notes in the file
```

### Add a CDC table

1. In the source database: `ALTER PUBLICATION edp_cdc ADD TABLE <table>;`
2. Add the table to `sources.yml` with `method: cdc`.
3. Run `make connector`, or wait for the next `ingest_shop_cdc` run. Changes are captured from this point, and that run loads the rows that already existed.

Column types for CDC tables are read from the source table, so there is nothing else to declare. Table and column descriptions are copied from the source's `COMMENT`s when the bronze and silver tables are created.

### Add a gold model

Add a `.sql` file under [dbt/models/gold](dbt/models/gold) or [dbt/models/marts](dbt/models/marts), and describe it in the folder's `.yml` file: a description for the model and every column, its tests, and under `meta` its `owner` (a team) and `domain`. A column that carries a glossary term or metric gets `meta: {glossary_term: <id>}`. A new source table also needs an entry in [dbt/models/staging/shop/_shop__sources.yml](dbt/models/staging/shop/_shop__sources.yml). Try it with `make run-dbt`. The model appears as new tasks in `transform_gold` within a minute or two; nothing in the DAG needs editing.

SQL in this repository is written with keywords, types and function names in upper case, names in lower case, and one space between tokens.

### Run a step by hand

`make run-batch`, `make run-cdc`, `make run-silver`, `make run-dbt` and `make run-maintenance` run the same code the DAGs run. Every ingestion step is safe to repeat: a second run adds nothing.

## Catalog

DataHub is loaded entirely from files in this repository, by the `catalog_datahub` DAG. Nothing is edited by hand in the DataHub UI; a change made there is overwritten by the next run.

| In DataHub | Defined in |
|---|---|
| Definition of every source table and column | `COMMENT` statements in [postgres/prod/init/01-schema.sql](postgres/prod/init/01-schema.sql). Bronze and silver copy them. |
| Definition of every gold and marts model and column | The dbt `.yml` files |
| Glossary: about 40 business terms and 29 metrics, each metric with its formula and the mart column that reports it | [datahub/metadata/glossary.yml](datahub/metadata/glossary.yml) |
| Which columns carry which term or metric | `meta.glossary_term` in the dbt `.yml` files; `column_terms` in [datahub/metadata/catalog.yml](datahub/metadata/catalog.yml) for source columns |
| Domains (9 business areas), teams, people and tags | [datahub/metadata/catalog.yml](datahub/metadata/catalog.yml). The company is invented. |
| Owner and domain of each table | `meta` in the dbt `.yml` files; `source_tables` in `catalog.yml` |
| Columns with personal data, tagged `pii` | `pii_columns` in `catalog.yml` |
| How tables join | The source's foreign keys, and the dbt relationship tests |
| Lineage, table to table and column to column | [ingestion/sources.yml](ingestion/sources.yml) up to silver; dbt's SQL after that |
| Row counts, null counts and value ranges | Read from Iceberg's own statistics; nothing to define |
| Test results | The dbt tests |

To add a metric: add a term under `Metrics` in `glossary.yml` with its formula, and put its id on the mart column that reports it.

## Operations

**Memory.** The stack is sized to fit Docker's 12 GB with all of it running, and only just. `make mem` shows use per container: about 8.5 GB in all when idle and up to about 10.7 GB while the pipelines run. That is why Spark and dbt work goes through one pool slot and the worker runs one executor at a time (`SPARK_WORKER_MEMORY` in `.env`). A Spark job started by hand with `make run-*` while a dbt run is under way waits up to two minutes for that executor. `COMPOSE_PROFILES` in `.env` selects the optional groups: `airflow`, `cdc`, `datahub`, `traffic`. DataHub is the largest at about 2.5 GB. To run without it, remove `datahub` from `COMPOSE_PROFILES` and set `DATAHUB_LINEAGE_ENABLED=false`.

**When Docker runs out of memory.** No container limit protects the total (see [Services](#services)). When all of Docker's memory is in use and its 1 GB of swap is full, Linux ends the largest process. Here that is the Spark application behind the SQL endpoint, which had grown to about 2 GB on a 1 GB heap. It happened twice in one day of continuous running. What you see: calls from a SQL client hang and fail for about two minutes, and a dbt task under way is retried. To check whether it happened:

```bash
docker run --rm --privileged --pid=host alpine dmesg | grep "Out of memory"
```

The Spark worker, Kyuubi and Airflow containers set `MALLOC_ARENA_MAX=2` to hold down what their Java processes use outside the heap. If it still happens, run without DataHub, or give Docker more memory or swap (Settings → Resources).

Idle use grows over some hours as the Java services fill their heaps. `make up` also reruns the one-off setup jobs on top of whatever is already running. With only 10 GB for Docker this once pushed the machine into swapping, which shows up as services turning unhealthy for no clear reason. If you see that, check Docker's memory setting first, or run without DataHub.

**A smaller shop.** Set `SEED_SCALE` in `.env` before the first start, for example `0.05` for 50,000 orders. To change it later, the source database has to be generated again: `make clean` deletes every volume, and the next `make up` starts from nothing.

**After the laptop sleeps.** Airflow does not replay every run it missed; the next run catches up, because each ingestion step continues from where it stopped. A run that starts in the first minute after waking can fail on expired storage credentials; it is retried automatically.

**Stopping.** `make down` stops everything, removes the containers and keeps all data. `docker compose stop` stops the containers and leaves them in place. After either, [Starting everything again](#starting-everything-again) brings the platform back. `make clean` deletes every volume after asking for confirmation.

**Retention.** Bronze and silver keep 7 days of snapshots, so time travel reaches back 7 days there. Gold and marts keep 1 day: a table rebuilt in full every hour leaves a full copy behind each time, and they can always be rebuilt from silver. Change this in [airflow/dags/maintenance.py](airflow/dags/maintenance.py) by passing `--snapshot-retention-days` or `--retention-overrides`.

**Rebuilding silver.** Silver can always be rebuilt from bronze: `make run-silver ARGS=--full-refresh`. Add `--tables orders,payments` to `ARGS` to rebuild only some.

**Rebuilding an incremental fact.** If one of the six incremental facts ever needs recomputing from scratch, for example after changing its SQL: in the scheduler container, `dbt run --full-refresh --select <model>`, or all of them with `make run-dbt` after adding `--full-refresh` to the command in the [Makefile](Makefile).

**Upgrading.** Image versions are in `.env`. Library versions (Iceberg jars, dbt, the DataHub client) are in [docker/Dockerfile](docker/Dockerfile); run `make build` after changing them. Spark is held at 4.1 because Iceberg 1.12 publishes no runtime for a newer Spark.

**Lineage looks incomplete in DataHub.** DataHub caches impact-analysis results for 5 minutes. The lineage graph on each dataset's page is always current.

## Security

This setup is for one machine. Before putting it on a shared server, note what is missing:

- Every port is bound to `127.0.0.1`. `HOST_BIND` in `.env` controls this.
- There is no TLS between services.
- The Spark SQL endpoint has no authentication, and DataHub's backend API accepts calls without a token.
- Secrets are in `.env` and are passed to containers as environment variables.
- Polaris uses the RustFS admin keys to issue short-lived credentials. Spark, dbt and DataHub never hold storage keys; they authenticate to Polaris with their own accounts (`svc_engine` read-write, `svc_reader` read-only).
- The `pii` tag in the catalog is a label. Nothing masks or restricts those columns.
- There are no backups.

## Repository layout

```
Makefile              every command this README uses; `make help` lists them
.env.example          versions, ports and sizes; `make init` copies it to .env and adds secrets
docker-compose.yml    includes compose/*.yml
compose/              services, one file per area
docker/               Spark, Kyuubi and Airflow images
postgres/prod/init/   the shop: schema, seed and accounts of the source database
postgres/meta/init/   databases of Polaris, Airflow and DataHub
polaris/              catalog, roles and service accounts
ingestion/            sources.yml and the Debezium connector config
spark/jobs/           batch ingest, CDC ingest, silver build, maintenance
spark/conf/           Spark settings shared by the cluster and Airflow
kyuubi/conf/          settings of the SQL endpoint
airflow/dags/         the five DAGs
dbt/                  staging, gold and marts models, their descriptions and tests
datahub/recipes/      what DataHub reads from each system
datahub/metadata/     the glossary, and the domains, teams and tags
datahub/              enrich_catalog.py: lineage, ownership and relationships
scripts/              .env generator, traffic simulator, Kafka topic viewer
PLAN.md               the design, the decisions behind it and what was measured
```
