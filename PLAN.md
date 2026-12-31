# E2E Data Platform — Design and Build Record

Status: **built and verified**. Sections 1 to 9 record v1 (2026-11-24): its design, the decisions behind it, and what was measured. [Section 10](#10-v2-a-larger-shop) records v2 (2026-11-27): a source the size of a medium retailer, a full dimensional model and a catalog that explains it. Where the two differ, section 10 is current. To run the platform, see [README.md](README.md). One item is open: whether the stack now has enough memory headroom to run all day (section 10.9). [Section 11](#11-v3-access-control-with-apache-ranger) (access control with Apache Ranger) and [section 12](#12-v4-a-marketplace-with-analytics-for-merchants-and-buyers) (a marketplace, with analytics for merchants and buyers) are proposals; nothing in them is built. [Section 14](#14-v6-clickhouse-instead-of-starrocks) (2026-12-30) records the move of the serving engine from StarRocks to ClickHouse; where earlier sections say StarRocks, read them as the record of their time.

## 1. What we are building

An open lakehouse platform that runs from one `docker compose` project:

- **Lakehouse:** Iceberg tables, catalogued by Polaris, stored in RustFS, processed by Spark.
- **Orchestration:** Airflow schedules every pipeline.
- **Transformation:** Spark builds bronze and silver; dbt builds gold and specialized datasets.
- **Two Postgres instances:** one for application metadata (Polaris, Airflow), one as the production source.
- **Two ingestion methods from the production source:** incremental batch and CDC.

v1 is done when a row changed in the production Postgres shows up in a gold table without manual steps.

## 2. Architecture

```
 postgres-prod ──JDBC, by watermark──────────► Spark batch job ──────┐
 (source OLTP)                                                       ├─► BRONZE ─► Spark merge ─► SILVER ─► dbt ─► GOLD + MARTS
      └──WAL──► Debezium ──► Kafka ──► Spark Structured Streaming ───┘

 Table format: Iceberg        Catalog: Polaris (Iceberg REST)        Files: RustFS (S3 API)

 Airflow     runs all of the above on a schedule, plus dbt and table maintenance
 postgres-meta   one instance, two databases: polaris, airflow
```

| Layer | Namespace | Built by | Contents |
|---|---|---|---|
| Bronze | `bronze` | Spark | Raw, append-only. Batch tables keep each row version once; CDC tables keep the raw change events. |
| Silver | `silver` | Spark | Current state per primary key, typed and deduplicated. Deletes are soft (`_is_deleted`). |
| Gold | `gold` | dbt | Dimensions and facts. |
| Marts | `marts` | dbt | Specialized datasets for one consumer or use case. |

## 3. Components and versions

Versions were checked against Docker Hub, Maven Central and PyPI on 2026-11-24.

| Component | Version | Note |
|---|---|---|
| RustFS | 1.0.6 | S3-compatible object store |
| Apache Polaris | 1.9.0 | Iceberg REST catalog; metadata in `postgres-meta` |
| Apache Iceberg | 1.12.0 | |
| Apache Spark | 4.1.4 | Not 4.3.0 (latest): Iceberg 1.12.0 publishes Spark runtimes only up to 4.1 |
| Apache Airflow | 3.4.0 | Python 3.12 image, LocalExecutor |
| dbt-core / dbt-spark | 1.12.7 / 1.11.1 | Connects through Kyuubi |
| Apache Kyuubi | 1.12.0 | SQL endpoint (JDBC) in front of Spark |
| Apache Kafka | 4.2.x | One broker, for CDC |
| Debezium (Kafka Connect) | 3.7.1 | Postgres connector, `pgoutput` |
| PostgreSQL | 18.x | Not 19.0: released weeks ago, and Debezium support for it is unverified |

## 4. Design decisions

**Deployment.** Docker Compose. The core services (both Postgres instances, RustFS, Polaris, Spark) always start; `airflow` and `cdc` are profiles, so a subset can run on a small machine. Kubernetes is out of scope for v1.

**Shared services.** Anything two components need runs once:

- `postgres-meta` holds the metadata databases for Polaris and Airflow.
- One Kafka broker (KRaft, no ZooKeeper) carries the CDC topics.
- Debezium writes JSON, so there is no separate schema registry.
- Airflow uses LocalExecutor, so there is no Redis and no Celery workers.
- RustFS is the only object store.

**Spark topology.** A standalone cluster (master and one worker), plus Apache Kyuubi as the SQL endpoint that dbt and SQL clients connect to over JDBC. Kyuubi runs the queries on a Spark application it starts on the cluster. It replaced Spark's own Thrift Server, which cannot list the lakehouse catalog's tables to clients. Airflow runs `spark-submit` in client mode against the cluster, so each job gets its own driver and executor. That application releases its executor when no query is running and stops entirely after 30 idle minutes.

The Spark and Airflow images share one jar set and one Python minor version (3.12). The stock Spark image ships Python 3.10, which would break Python UDFs submitted from Airflow.

**Resource limits.**

- Every container gets a memory limit and every JVM an explicit heap cap. The defaults are large: Kafka takes a 1 GB heap and Kafka Connect up to 2 GB.
- Airflow starts 4 task worker processes instead of the default 32, which it creates at boot whether or not tasks are running.
- Airflow runs without the triggerer. Only deferrable operators need it, and no DAG here uses one.
- All Spark work goes through one Airflow pool with a single slot, so ingestion, dbt and maintenance never run at the same time and only one executor is alive at once.
- The SQL endpoint's Spark application returns unused heap when idle and stops after 30 minutes without a connection.
- Setup containers (bucket, catalog, migrations) exit when they finish.

**Storage credentials.** Polaris vends short-lived, table-scoped S3 credentials to Spark. Polaris's own RustFS guide runs this way, so Spark and dbt never hold the RustFS root keys.

**Catalog access.** One Polaris principal per service with its own role: `svc_engine` (read-write) for Spark and dbt. Its credentials are generated into `.env` and applied by the setup script.

**Config-driven ingestion.** One YAML file lists every source table with its primary key and method. Adding a table means adding a few lines, not writing a job.

**Choosing a method.** Batch is the default: it is quick to get working and easy to debug. CDC is for large tables that change often, tables where deletes matter, and tables with no reliable `updated_at`.

**Batch incremental.** Spark reads rows whose `updated_at` is past the last loaded value, with a short overlap for late commits, and inserts only row versions bronze does not have yet. Re-running a load never duplicates data. This method cannot see hard deletes.

**Batch full reload.** A batch table with no watermark column is read in full each run and compared with its last known state. Changed rows are appended, and rows that disappeared are recorded as deletes. Suitable for small tables only.

**CDC.** Debezium reads the Postgres WAL into Kafka, one topic per table. A Spark Structured Streaming job appends the change events to bronze. Silver applies them in log order, including deletes. A table added later is backfilled on request (`make cdc-snapshot`).

**Silver merge.** One Spark job for both methods: take the bronze rows newer than what silver holds, keep the latest version per key, `MERGE` into silver.

**dbt.** Runs inside the Airflow image in its own virtualenv, so its dependencies cannot conflict with Airflow's. Sources are the silver tables. Staging models are ephemeral, so they create nothing in the lakehouse. Models carry tests (unique, not-null, relationships, accepted values). Cosmos renders the project in Airflow as one task per model and per test group, so a failure is visible and retryable on its own.

**Table maintenance.** A daily DAG compacts small files and expires old snapshots; streaming writes need this.

**Secrets.** All credentials live in `.env`, which is gitignored. The repository has no template for it.

## 5. Build phases

Each phase ended with the check in the last column, and all passed. As a final check, every volume and the `.env` were deleted and the platform was rebuilt with `make up` and `make dags`: all services were healthy in 94 seconds, the four pipeline DAGs ran green on their own in about 3.5 minutes, and gold matched the source row for row.

| # | Phase | Delivers | Check |
|---|---|---|---|
| 0 | Scaffold | Git repo, compose files with profiles, `.env.example`, Makefile | `docker compose config` is valid |
| 1 | Storage and catalog | Both Postgres instances, RustFS bucket, Polaris with catalog, principals and roles | An Iceberg table is created and read through the Polaris REST API |
| 2 | Spark | Custom image, master, worker, SQL endpoint | Spark SQL writes a table whose files land in RustFS; a JDBC query returns it |
| 3 | Batch ingestion | Source schema and seed data, batch job, silver merge | Silver row counts match the source; a second run adds nothing; a source update propagates |
| 4 | CDC ingestion | Kafka, Debezium connector, streaming job | An insert, an update and a delete in Postgres each reach silver |
| 5 | Airflow | Custom image, services, ingestion DAGs | Both ingestion DAGs finish green from the UI |
| 6 | dbt | Project, gold and marts models, tests, DAG | `dbt build` passes; the DAG is green |
| 7 | Operations | Maintenance DAG, README with runbook | A new team member can go from clone to running pipelines using the README alone |

## 6. Repository layout

```
docker-compose.yml        includes compose/*.yml
compose/                  one file per profile
docker/                   Spark and Airflow image builds (one Dockerfile, shared jar list)
postgres/                 init scripts: metadata databases; source schema, seed, replication setup
polaris/                  catalog, principal and role setup
ingestion/                sources.yml (the table list) and the Debezium connector config
spark/jobs/               batch ingest, CDC stream, silver merge, maintenance
airflow/dags/             ingestion, dbt, maintenance
dbt/                      models: staging, gold, marts
scripts/                  .env generator and source traffic simulator
```

## 7. Memory

| Group | Estimate (idle / peak) | Measured idle |
|---|---|---|
| Spark (master, worker, SQL endpoint) | 1.2 / 3.5 GB | 1.4 GiB |
| A component since removed | 2.4 / 2.4 GB | 2.5 GiB |
| Airflow (API server, scheduler, DAG processor) | 1.2 / 1.4 GB | 1.4 GiB |
| Kafka and Debezium | 1.0 / 1.0 GB | 0.9–1.1 GiB |
| Postgres ×2, RustFS, Polaris | 0.8 / 0.8 GB | 0.6 GiB |
| **Total** | **6.6 / 9.1 GB** | **6.2 GiB** |

Measured peak for the whole stack, while the pipelines ran for the first time on a fresh install: **8.0 GiB**. Docker Desktop is set to 10 GB, which gives containers 9.7 GiB.

After about six hours of running, idle use had grown to **7.5 GiB** as the JVMs filled their heaps. At that level a `docker compose up` on the running stack, which reruns the one-off setup jobs, exhausted memory once: the machine swapped, health checks timed out, and a setup job was killed. It recovered without data loss. Since then that setup job has a heap cap, the Kafka and Airflow health checks no longer start a JVM or an Airflow process each time, and Docker Desktop was raised to **12 GB** (11.7 GiB for containers).

**Considered and not adopted**

- **One Spark process instead of a cluster.** A single process serving dbt over JDBC and jobs over Spark Connect. Tested on 4.1.4 and it works; it would cut Spark's peak to about 2.0 GB. Not adopted: you chose to keep a real cluster.
- **Debezium Server instead of Kafka Connect.** Saves an estimated 0.2–0.3 GB, but each instance serves one source. Kafka Connect hosts every later connector in the worker already paid for.
- **Merging the two Postgres instances.** Saves about 0.1 GB and removes the isolation between the production source and platform metadata.
- **`airflow standalone`.** It runs the same processes in one container, so it saves nothing.
- **CDC without Kafka (for example Flink CDC).** Flink costs more than Kafka Connect.

## 8. Decisions taken

Chosen by the project owner:

- **Spark stays a real cluster** (master, worker, and a SQL endpoint) rather than a single process.
- **Kyuubi is the SQL endpoint,** so SQL clients can browse the lakehouse tables.
- **Docker memory is 12 GB**, so the full stack runs together with headroom. It was 10 GB at first, which proved too tight after some hours of running.
- **Ingestion is a hybrid:** batch by default, CDC where the table warrants it.
- **CDC is loaded on a schedule only.** Debezium captures changes continuously; Airflow loads them into the lakehouse every 10 minutes. An always-on streaming mode per table was built and then removed at the owner's request.
- **The source is always active.** A `traffic` service simulates the application with inserts, updates and deletes every 15 seconds, using its own database account.
- **dbt runs through Cosmos,** for per-model visibility in Airflow. Since 2026-12-28 only for the nightly marts; gold is one dbt process (12.11).

Defaults applied because no other choice was given; each is easy to change:

- **Source data** is a sample e-commerce schema.
- **Method per table:** batch for `customers` and `products`, full reload for `countries`, CDC for `orders`, `order_items` and `payments`.
- **CDC runs every 10 minutes** from Airflow rather than as an always-on stream. The schedule is in `ingestion/sources.yml`.
- **One machine.** Section 9 and the README list what a shared server would need.

Found during the build:

- **Polaris 1.9** no longer creates its database schema; the metadata database init script does.
- **Polaris** must be told to allow `DROP TABLE ... PURGE`; it is off by default.
- **The Airflow image is 3.5 GB**, because it carries Spark, a JRE and dbt.
- **Polaris caches storage credentials** on a timer that does not advance while the machine sleeps, though the credentials still expire. After a long sleep every query failed until Polaris was restarted. The cache is now one minute instead of thirty.
- **Tables refresh at different speeds,** so with live traffic a fact can reach gold before its dimension row. The two fact-to-dimension dbt checks warn instead of failing.
- **Spark's own JDBC server does not list Iceberg tables** to SQL clients: its "list tables" calls read only Spark's built-in catalog, and no catalog other than a Hive Metastore can back that. A workaround that mirrored every table as a view was replaced the same day by Kyuubi, which lists the lakehouse catalog natively.

## 9. Not in v1

- Kubernetes or Helm deployment
- A second query engine (Trino), notebooks, or a BI tool
- SSO; every UI uses local accounts
- TLS between services, backups, high availability
- CI/CD for DAGs and dbt models
- Data quality tooling beyond dbt tests
- Authentication on the Spark SQL endpoint

## 10. v2: a larger shop

Status: **built and verified** (2026-11-27). This section records what was built, what changed from the proposal, and what was measured.

### 10.1 Summary

The platform carries a business now: a source database sized like a medium-sized online retailer, a full dimensional model on top of it, and a description of every table and column. No service was added.

| | v1 | v2 |
|---|---|---|
| Source tables | 6 | 27 |
| Seed data | 5,000 orders over 90 days, about 23,000 rows | 1,000,000 orders over 12 months, 14.8 million rows |
| Gold models | 4 | 21 (8 dimensions, 13 facts) |
| Marts | 3 | 19 |
| dbt tests | 26 | 169 |

**Decisions taken**

| # | Question | Decision |
|---|---|---|
| 1 | Which tables? | All 27 of section 10.2. |
| 2 | How much history? | A realistic medium-sized retailer: about a million orders over 12 months. |
| 3 | One Airflow task per dbt model and per test group? | One task per model, which builds it and runs its own tests; a test that compares two models has a task of its own. The layout first proposed, a task per model and another per test group, was measured: 108 tasks and 22 minutes for a first run, against 68 tasks and 12 minutes. |
| 4 | How is gold refreshed at this size? | The six largest facts are incremental: each run recomputes the rows whose inputs changed. Everything else is rebuilt in full. |
| 5 | How long are old table versions kept? | 7 days for bronze and silver, 1 day for gold and marts. |

Added by the owner during the build:

- **Faster initial data.** Both the seed and the first load into the lakehouse were redesigned for speed (sections 10.2 and 10.5).
- **SQL style.** Keywords, types and function names in upper case, names in lower case, one space between tokens and no alignment padding, in every SQL file and SQL string.

### 10.2 Source database

Eight business areas, 27 tables. Tables that change state often or can be hard-deleted go through CDC; the rest go through batch.

| Area | Table | Method | Rows |
|---|---|---|---|
| Reference | `countries` | batch, full reload | 25 |
| | `categories` | batch, full reload | 156 (12 departments, 144 categories) |
| | `brands` | batch, full reload | 400 |
| | `warehouses` | batch, full reload | 4 |
| | `carriers` | batch, full reload | 8 |
| Catalogue | `suppliers` | batch, incremental | 250 |
| | `products` | batch, incremental | 8,000 |
| | `product_price_history` | batch, incremental | 24,000 |
| Customers | `customers` | batch, incremental | 300,000 |
| | `customer_addresses` | batch, incremental | 390,000 |
| Marketing | `promotions` | batch, incremental | 150 |
| Sales | `carts` | CDC | 338,000 (the last 30 days) |
| | `cart_items` | CDC | 739,000 |
| | `orders` | CDC | 1,000,000 |
| | `order_items` | CDC | 2,400,000 |
| | `order_status_history` | CDC | 3,900,000 |
| | `payments` | CDC | 1,035,000 |
| | `refunds` | CDC | 94,000 |
| Fulfilment | `shipments` | CDC | 1,010,000 |
| | `returns` | CDC | 77,000 |
| | `return_items` | CDC | 115,000 |
| Inventory and procurement | `inventory_levels` | CDC | 32,000 (composite key: product and warehouse) |
| | `inventory_movements` | batch, incremental | 2,760,000 |
| | `purchase_orders` | batch, incremental | 13,800 |
| | `purchase_order_items` | batch, incremental | 387,000 |
| Service | `product_reviews` | batch, incremental | 119,000 |
| | `support_tickets` | batch, incremental | 63,000 |

Every table and column has a `COMMENT`; there are 45 foreign keys. The database is 1.9 GB.

**How the seed is made realistic.** Order volume doubles over the year, follows a weekly pattern and peaks around late November, mid December and a summer sale. A loyal 15% of customers place half the orders, so most customers buy once or twice and a few buy often. A tenth of the products take a third of the order lines. Each order has a timeline (paid, shipped, delivered, or cancelled), and a step that would fall after "now" has not happened, which is what leaves recent orders pending or in transit. About 94% of parcels arrive by the promised date, 8% of delivered orders have a return, 7 carts in 10 are abandoned. Suppliers restock each warehouse every 30 days on their own day of the cycle, so the stock ledger never goes negative, stock on hand equals the sum of the movements, and about 3.5% of product and warehouse pairs are out of stock at any time.

**How the seed is made fast.** It is set-based SQL in [postgres/prod/init/sql](postgres/prod/init/sql), run by `02-seed.sh` in four stages: one session generates the orders as working tables, seven sessions load the target tables side by side, nine sessions build indexes and check foreign keys side by side, and a last step sets the identity counters and triggers. Tables are loaded bare and indexed afterwards. It loads 14.8 million rows in 47 seconds on its own, and in about 2 minutes while the rest of the platform is starting. `SEED_SCALE` in `.env` scales everything.

**Checks the seed passes** at full size: order totals equal their lines; no order precedes its customer; every paid order has a payment; no payment is refunded for more than was paid; the status history ends at the order's status; stock on hand equals the ledger and the ledger never goes negative; every foreign key is valid.

**Traffic.** [scripts/traffic.sql](scripts/traffic.sql) moves the shop on by about one order every 15 seconds and touches every table: carts fill, convert or are abandoned and purged; orders are paid, packed, shipped and delivered; some are cancelled, returned and refunded; unpaid orders are deleted with everything attached; stock leaves with each shipment and returns with purchase receipts; customers, products, prices, promotions, reviews and tickets change. It picks rows by id or through partial indexes on open rows, so a round takes about 20 ms on the full database. The checks above still pass after hundreds of rounds.

### 10.3 Lakehouse models

Bronze and silver follow [ingestion/sources.yml](ingestion/sources.yml): 27 entries. dbt has one ephemeral staging model per silver table.

**Gold: 8 dimensions.** `dim_dates`, `dim_customers`, `dim_products`, `dim_categories`, `dim_suppliers`, `dim_warehouses`, `dim_carriers`, `dim_promotions`.

**Gold: 13 facts.** `fct_orders`, `fct_order_items`, `fct_payments`, `fct_refunds`, `fct_shipments`, `fct_returns`, `fct_carts`, `fct_inventory_levels`, `fct_inventory_movements`, `fct_purchase_order_items`, `fct_product_price_changes`, `fct_product_reviews`, `fct_support_tickets`.

**Marts: 19.**

| For | Marts |
|---|---|
| Sales | `daily_sales`, `monthly_sales`, `category_performance`, `product_performance` |
| Customers | `customer_360`, `customer_cohort_retention`, `customer_rfm_segments` |
| Marketing | `promotion_performance`, `cart_conversion_daily` |
| Fulfilment | `fulfilment_daily`, `carrier_scorecard`, `returns_by_reason` |
| Inventory and procurement | `inventory_health`, `supplier_scorecard` |
| Finance | `revenue_and_margin_daily`, `payment_reconciliation`, `kpi_daily` |
| Service | `support_overview_weekly`, `product_ratings` |

Every model and each of its 499 columns has a description. There are 169 tests: keys, accepted values, and a relationship test from each fact to its dimensions. The four relationship checks that cross the CDC and batch schedules warn instead of failing.

**Incremental facts.** `fct_orders`, `fct_order_items`, `fct_payments`, `fct_shipments`, `fct_carts` and `fct_inventory_movements` are incremental models partitioned by month. Each stamps its rows with `_refreshed_at`; the next run collects the keys whose silver rows changed since then, in the fact's own table and in the tables it joins, recomputes those rows and merges them. A step after the merge removes rows deleted at the source. `fct_carts` keeps carts the application has purged, because conversion is followed for longer than 30 days.

### 10.4 Descriptions

Every table and column is described where it is defined, and SQL clients show the descriptions.

| What | Defined in |
|---|---|
| Source tables and columns | `COMMENT` statements in the source schema |
| Source primary keys and 45 foreign keys | the schema itself |
| Bronze and silver | copied from the source into the tables themselves when they are created |
| Gold and marts | the dbt `.yml` files |

### 10.5 What changed in the platform

The volume changed more than the seed. Each of these was found by running at size, not planned in advance.

**The first load reads the source directly.** The proposal expected Debezium's own snapshot to push about 11 million existing rows through Kafka, and estimated 1 to 2 hours. Instead Debezium now captures changes only (`snapshot.mode: no_data`), and the first run of `ingest_cdc.py` reads each table straight from Postgres in parallel key ranges and writes the rows to bronze as snapshot events (`op = r`, `lsn = 0`). Any captured change sorts after them, so it does not matter which of the two is read first. The connector is registered before that read, so no change in between is lost. Bronze is still the one source silver is built from, and `--full-refresh` still works. The same parallel read serves the first load of large batch tables. A table added later is loaded the same way on its first run; `make cdc-snapshot` is no longer needed for that.

**Silver reads exactly what is new.** v1 re-read 15 minutes of bronze before its watermark on every run. At 23,000 rows nobody noticed that this always re-merged the previous load. Silver now records the bronze snapshot it last read and reads what was appended after it (Iceberg's incremental read). The timestamp watermark remains as the fallback for when that snapshot has been expired.

**Large silver tables are partitioned by day** (`partition_by` in `sources.yml`). A routine merge into `silver.shop_orders` touches 2 or 3 day files out of 366.

**The first silver build caches nothing** and writes partitioned tables one file at a time. With Iceberg's default (fanout), a task building a year of day partitions holds hundreds of Parquet writers open; with a 1 GB executor the first full-size run failed on the four largest tables for that reason, and passed after the change. The executor stays at 1 GB.

**Six facts are incremental** (section 10.3), with an overlap of 3 minutes. With the 30 minutes first chosen, the run after a full build merged every row again, which takes several times longer than building the table: on a new install gold is built only minutes after silver.

**Retention is per layer**: 7 days for bronze and silver, 1 day for gold and marts.

**Descriptions travel with the data.** Bronze and silver tables are created with the source's table and column comments; gold and marts tables carry their dbt description.

**The SQL endpoint's driver keeps less and fails cleanly.** It serves hundreds of dbt queries in a row. With the cluster-wide defaults for what the Spark UI retains, its 1 GB heap filled after about 400 queries; it then lost the cluster without dying, and the dbt task in progress hung. It now retains 20 queries instead of 200, broadcasts only tables under 2 MB, and exits on an out-of-memory error, so that Kyuubi starts a fresh one for the task's retry. That was then seen to work: after three dbt runs in a row on one application the heap filled again, the driver exited, and the task under way was retried on a new one two minutes later. The application now stops after 10 idle minutes instead of 30, so each hourly run starts with a fresh one, and dbt tasks have two retries. The heap still fills over many hundreds of queries; what accumulates was not identified. The heap is also not the whole story: most of this process's growth is outside it, and twice it was Linux that ended it (section 10.9).

**One executor at a time.** dbt and the Spark jobs already took turns through the Airflow pool, but the SQL endpoint keeps its executor for two minutes after its last query, so a job starting in that time ran a second one beside it, and the stack peaked at 11.9 GiB of the 11.7 Docker has. The worker now has memory for exactly one executor (`SPARK_WORKER_MEMORY=1g`), and dbt tasks rank ahead of ingestion tasks in the pool, so a dbt run goes through in one piece and the executor changes hands twice an hour, not after every task. Releasing the idle executor sooner was tried first (20 seconds): it was then dropped between dbt tasks, and each new one took about a minute to arrive.

**`postgres-prod`** has a health check over TCP, so the service turns healthy only once the seed is complete, 512 MB of shared memory for parallel queries, and a 2 GB limit that is reached only while seeding.

### 10.6 Measured

On the development machine (16 GB, 12 GB for Docker), at full size.

**A new install**

| Step | Time |
|---|---|
| `make up`, including the seed | 2.5 min (the seed takes 47 s on its own, about 2 min while every other service is starting) |
| First batch load: 16 tables to bronze, then silver | 67 s and 73 s |
| First CDC load: 11 tables, 10.9 million rows to bronze, then silver | 77 s and about 3.5 min |
| First dbt run: 40 models built in full, 169 tests | 12.4 min in 68 tasks |
| First catalog load | 2.8 min |
| From `make dags` to a complete catalog | 22 min |

The proposal's estimate for the same was 1.5 to 3 hours.

**Routine runs**

| Run | Time | Note |
|---|---|---|
| `ingest_shop_cdc`, every 10 minutes | about 2.5 min of work | 11 tables merge in about 50 s; the rest is two Spark start-ups |
| `ingest_shop_batch`, hourly | about 2 min of work | |
| `transform_gold`, hourly | 10 to 15 min | 10.0 measured with nothing restarting; 17 when the SQL endpoint's Spark application restarted mid-run (section 10.5) |
| `maintain_lakehouse`, nightly | 3.6 min for 94 tables | |

**Memory.** 8.5 GiB idle between runs, and a peak of 10.7 GiB while the pipelines run, of the 11.7 GiB Docker has. Before the worker was limited to one executor the peak was 11.9 GiB. v1 peaked at 8.0 GiB; the difference is the size of the data in the Spark and dbt processes, not new services. By that count there is about 1 GiB of headroom with everything running, and a component since removed accounts for 2.5 GiB of the total. That headroom is not enough to run all day: the VM ran out of memory twice on 2026-11-27 (section 10.9). The 10.7 GiB came from sampling `docker stats` during earlier runs, and was not the worst moment.

**Disk.** After the first load of a new install: 3.1 GB for the source database, 0.9 GB for the whole lakehouse, 2.2 GB for Kafka (most of it index files Kafka allocates up front) and 0.2 GB for the rest, 6.3 GB in all. After two hours of running the lakehouse was at 1.5 GB. The images take about 16 GB. The proposal had estimated 15 to 25 GB of data.

### 10.7 Checks

| # | Phase | Result |
|---|---|---|
| 1 | Source schema, comments, seed, access | 27 tables, every table and column commented, 45 foreign keys valid, 22 integrity checks pass at full size |
| 2 | Traffic | 700 rounds on the full database without an error; the integrity checks still pass afterwards |
| 3 | Ingestion | After several cycles with traffic in between, all 27 silver tables match the source row for row; a second run adds nothing; the composite-key table merges correctly; deleted rows are flagged; a merge rewrites 2 or 3 day files |
| 4 | Gold | `dbt build` passes; 20 totals compared between the source and gold or marts agree to the cent, after incremental merges and deletes |
| 5 | Marts | Built from gold; covered by the same comparison |
| 6 | Run time, memory and disk | Section 10.6 |
| 7 | Documents | README and this record |

As in v1, the last check was from nothing: every volume deleted, then `make up` and `make dags`. Every table reached silver on the first attempt, all four pipeline DAGs went green within 22 minutes, and the catalog was complete. Two things in that run were not as designed, and neither came from the platform: the machine went to sleep during `make up`, Docker failed one request on waking, and `make up` had to be run a second time; and because the DAGs were unpaused while Kafka Connect was still starting, the first connector check failed and was retried by Airflow two minutes later.

### 10.8 Running it, service by service

v2 adds no service, so the order and the commands are those in the README under "Starting everything again". What differs on a new install:

| Step | On a new v2 install |
|---|---|
| `docker compose up -d --wait postgres-prod` | Generates the shop first, 14.8 million rows, and returns when it is complete: about a minute on its own. Check with `make psql-prod`: `SELECT COUNT(*) FROM orders;` gives about 1,000,000. |
| `docker compose up -d --wait kafka-connect`, then `make connector` | Debezium starts capturing changes. It sends no existing rows. |
| `make dags` | The first load. `ingest_shop_batch` and `ingest_shop_cdc` read every existing row from the source and build bronze and silver; `transform_gold` starts once both have finished. Check with `make sql`: `SELECT COUNT(*) FROM gold.fct_orders;` |

Every later start is `make up`, and takes about as long as it did in v1.

### 10.9 Found during the build

- **Spark turned one query into a cross join.** In `fct_order_items`, a filter of the form `x IN (subquery)` on a table that the subquery also reads, next to an `OR`, was planned as a join without a condition: 696 million rows, and five minutes instead of twenty seconds. The filter was not needed and was removed; the changed-keys logic is written as plain unions and joins.
- **Iceberg 1.12 no longer accepts the `snapshot-id` read option** for time travel. `SELECT ... VERSION AS OF` is used. The incremental options `start-snapshot-id` and `end-snapshot-id` still work.
- **Iceberg writes partitioned tables with fanout by default**, which is what ran the first silver build out of memory (section 10.5).
- **Docker gives a container 64 MB of shared memory**, which Postgres exhausts on a parallel query over a million rows. `postgres-prod` has 512 MB.
- **`docker compose up --dry-run` never returns** when a service waits on another's health, so it is useful for seeing what a command would start and nothing more.
- **An incremental merge is not faster than a rebuild here.** Recomputing 1% of `fct_orders` and merging it takes about as long as building the table in full, because both read the same inputs. What the incremental facts save is storage: a merge rewrites the current month, a rebuild leaves a full copy behind every hour.
- **A killed executor takes about a minute to replace** on the standalone cluster, which is why the SQL endpoint keeps its one for the length of a dbt run.
- **Linux, not Java, ended the SQL endpoint's Spark application, twice.** The VM's kernel log has two out-of-memory kills on 2026-11-27, at 13:18 and 15:16 UTC. Both took that process, at 1.7 and 2.0 GB resident on a 1 GB heap. Neither was a container reaching its own limit: the limits add up to 19 GB, the VM has 11.7 GiB and 1 GB of swap, and at the second kill both were full. That one came 80 seconds after a dbt run ended, with a CDC ingestion run and a catalog load under way. A SQL client saw it as a call that hung for 63 seconds and failed; a new application was up 74 seconds after the kill. The first kill may be the restart that section 10.5 puts down to a full heap. That was not checked at the time, and the log is gone with its container; the log of the second has no `OutOfMemoryError`.
- **A fix for it is in place and not yet confirmed.** The Spark worker, Kyuubi and Airflow containers now set `MALLOC_ARENA_MAX=2`. Without it, a seven-minute-old application that had served only a few calls already held 66 allocator regions (175 MB); with it, 2. The one dbt run measured with the setting was stopped after eight minutes, with the application at 1.3 to 1.4 GB, of which 0.76 GB was heap, and still growing. Still to do: one full dbt run, the application's size at the end of it, and the VM's free memory through the catalog load that follows. To read the kernel log: `docker run --rm --privileged --pid=host alpine dmesg | grep "Out of memory"`.

### 10.10 Not included

- A BI tool or real dashboards
- A second source system
- Slowly changing dimensions with history (dimensions show current state, as in v1)
- Multiple currencies (orders stay in USD)
- Data quality tooling beyond dbt tests

## 11. v3: access control with Apache Ranger

**Proposed on 2026-11-28. Nothing below is built. Awaiting approval.**

### 11.1 What this adds

Today anyone who can reach the SQL endpoint can read and change every table: the endpoint asks for no password, and it reads the lakehouse with one account that may do everything. This adds rules about who may see what, applied to every query that comes through the SQL endpoint:

- **Tables.** Which teams may read which tables, and who may write.
- **Columns.** Personal data and cost figures masked or hidden, depending on the team.
- **Rows.** A person sees only the rows meant for them, for example one sales region.

The rules live in Apache Ranger. A Spark plugin from the Kyuubi project applies them inside the Spark application that runs the queries.

### 11.2 What was checked, and what was not

Read on 2026-11-28 in the Kyuubi 1.12.0 source and documentation, on Maven Central and on Docker Hub:

| Question | Finding |
|---|---|
| Does the plugin work with Spark 4.1? | Kyuubi lists 4.1 as supported. The published jars are for Scala 2.12 only, and Spark 4 is Scala 2.13, so the plugin has to be built from the Kyuubi source (`-Pscala-2.13 -Pspark-4.1`, JDK 17). |
| Does it handle Iceberg tables? | By the source, yes: it checks the kind of table scan Iceberg uses, and Kyuubi has test suites for row filters and for masks on Iceberg. A table is named to Ranger by namespace and table (`gold`, `dim_customers`); the catalog name is not part of it. |
| Whose rules apply on a shared engine? | Those of the person logged in to the Kyuubi session, not of the account the engine runs as. A person's groups can be taken from Ranger itself. |
| Which Ranger? | The plugin is built against the Ranger 2.6 client. Official images exist up to 2.9.0. Ranger needs a database, and Postgres is supported. Solr, for its audit screen, is optional. |
| Can a session switch the plugin off? | The plugin refuses `SET` on the settings that would, and Kyuubi can refuse them when a session opens. |

Not checked, because nothing has been run: that the build succeeds, that Ranger installs on Postgres 18, and that masks and row filters take effect on tables read through Polaris. Step 1 answers these before anything else is built.

### 11.3 Design

```
 SQL client ───► Kyuubi ───► Spark application ───► Polaris, RustFS
  name and       checks       plugin: allow or
  password       the login    refuse, mask, filter
                    │               ▲
                    ▼               │  downloads the rules every 30 seconds
              postgres-meta    ranger-admin ◄─── ranger-setup
              (logins)         (rules, UI)       loads ranger/access.yml
```

| Piece | What it is |
|---|---|
| `ranger-admin` | A new service in a new group, `ranger`: the server that holds the rules, with a UI on `localhost:6080`. Its database is a fourth one in `postgres-meta`. Heap of 512 MB to start with. |
| `ranger-setup` | A one-shot container. It creates the users, groups and rules in Ranger from one file, `ranger/access.yml`. Rules are not edited in the UI: as with the catalog, what is in the repository wins. |
| The plugin | One jar, built in a new stage of `docker/Dockerfile` and added to the Kyuubi image. Switched on in `kyuubi-defaults.conf` only. |
| Logins | Kyuubi checks name and password against a table in `postgres-meta` (its JDBC authentication). Passwords are generated into `.env`; the table holds only hashes. |

**Checked:** every query through the SQL endpoint, so SQL clients and dbt. dbt logs in as a service user with full rights on gold and marts.

**Not checked:** the Spark jobs Airflow submits (ingestion, silver, maintenance). They are the platform itself and do not load the plugin.

### 11.4 The rules proposed

Users and groups are the people and teams of one invented company, to be written down with the rules.

**Tables**

| Who | Bronze and silver | Gold | Marts |
|---|---|---|---|
| Data Platform | Read and write | Read and write | Read and write |
| Analytics Engineering, and the service user `dbt` | Read | Read and write | Read and write |
| Finance | None | Read | Read, all |
| Sales Analytics, Customer Insights, Growth Marketing, Operations, Supply Chain, Customer Support | None | Read | Read: their own, and the shared ones |
| Shop Engineering | None | None | None |

"Their own" are the marts listed for each team in the README. The shared ones are `kpi_daily`, `daily_sales`, `monthly_sales`, `category_performance` and `product_performance`. So `revenue_and_margin_daily`, `payment_reconciliation` and `supplier_scorecard` are closed to most.

**Columns**

| Columns | Who sees them in full | What everyone else sees |
|---|---|---|
| `email`, `full_name`, `phone` of customers, in `gold.dim_customers`, `marts.customer_360` and silver | Customer Support, Data Platform | Customer Insights: a hash, which can be counted and joined on but not read. Others: email and name blanked, the last 4 digits of the phone |
| Cost and margin, wherever they appear in gold and marts: `unit_cost`, `cost_amount`, `cost_of_goods`, `margin_amount`, `gross_margin`, `gross_margin_rate`, `list_margin`, `list_margin_rate` | Finance, Supply Chain, Analytics Engineering, Data Platform | `NULL` |
| `contact_email` of suppliers | Supply Chain, Data Platform | `NULL` |

**Rows**

| Rule | Tables | Who it applies to |
|---|---|---|
| Only customers who agreed to marketing (`marketing_opt_in = true`) | `gold.dim_customers` | Growth Marketing |
| Only the person's own sales region. `region` is AMER, EMEA or APAC and is set per person | `gold.dim_customers`, `marts.customer_360` | Sales Analytics. Priya Raman gets EMEA; a second analyst is added for APAC so that the difference can be seen |
| The same region rule on orders, by the ship-to country | `gold.fct_orders` | Sales Analytics. This needs a filter that looks up a country's region. If the plugin cannot do that, `fct_orders` gets a `ship_to_region` column instead |

This is a starting set that shows each kind of rule once or twice. It is one file to change.

### 11.5 Steps

| # | Step | Done when |
|---|---|---|
| 1 | **Trial** on a second, small Compose project (`edpdev`, 5% of the data): build the plugin, start Ranger on Postgres 18, and try one table rule, one mask and one row filter on a real table as two different users | All three take effect. **If they do not, I stop and report.** The fallback is restricted copies of tables built by dbt, without Ranger |
| 2 | Build it in: the `ranger` group, the image stage, the plugin settings, logins, `ranger/access.yml` and its loader | `make up` brings it up from nothing, and also on the existing volumes |
| 3 | Checks: `make test-access` logs in as several people and compares what each sees (tables refused, values masked, row counts) with what the file says. It also tries the known ways around: switching the plugin off, reading files directly, time travel, Iceberg's metadata tables, functions that call Java | All pass, or each failure is listed as a limit in 11.6 |
| 4 | Run at full size: a dbt run and the ingestion DAGs with the plugin on, with memory and run time measured | Reported against section 10.6 |
| 5 | README: an access control section, the architecture diagrams, how to add a person or a rule. This section becomes the record | |

The first build of the plugin downloads Kyuubi's build dependencies; I expect 10 to 20 minutes, cached afterwards. The Ranger image is a 1.3 GB download.

### 11.6 What this will not do

- **It guards one door.** The rules apply to queries through the SQL endpoint. The engine's own catalog account can still read everything, so anyone who can run `docker exec` or read `.env` is outside the rules. That is the same as today.
- **A determined SQL user may get around it.** Spark SQL has functions that call Java (`reflect`, `java_method`), which could read the engine's catalog password from its environment. Step 3 tests this. Closing it properly means a second, read-only engine for people, which would cost 1.5 to 2 GB of memory and is not part of this proposal.
- **Passwords cross `localhost` unencrypted.** There is still no TLS.
- **No searchable audit trail.** The plugin can log each decision to the Kyuubi log. Ranger's audit screen needs Solr, another service; left out.
- **No rules by tag.** "Mask everything tagged `pii`" needs Ranger's tag service and something to feed it. The loader gets the same result by writing one mask rule for each column the file lists.

### 11.7 Decisions for you

| # | Question | My recommendation |
|---|---|---|
| 1 | Add a password login to the SQL endpoint? Without one, anyone can type another person's name and get that person's rules. It changes how DBeaver and `make sql` connect: a name and a password. | Yes |
| 2 | Ranger 2.6.0, the version the plugin is built against, or the newest, 2.9.0? | 2.6.0. A newer server usually works with an older plugin, but that is one more unknown in step 1 for no gain here |
| 3 | The rules of 11.4 as proposed, or your own? | As proposed, to start |

## 12. v4: a marketplace, with analytics for merchants and buyers

**Proposed on 2026-11-28; the direction was approved the same day, with one instruction: make it as true to a platform like Shopee or Lazada as possible.** Sections 12.3 to 12.5 were rewritten for that. Nothing below is built yet. It replaces the shop of section 10 and changes what section 11 protects; section 11's mechanism stands, its rule set (11.4) will be rewritten for the tables below.

### 12.1 What changes

The source stops being one retailer and becomes a marketplace in the manner of Shopee or Lazada: many merchants sell to many buyers, and the platform earns commission and advertising. The platform then serves two purposes, with different needs:

| | Internal analytics | Analytics for merchants and buyers |
|---|---|---|
| Who asks | The platform company's own teams | A merchant looking at their shop; a buyer looking at their account |
| Kind of query | Any SQL, over everything | A fixed set of questions, each about one merchant or one buyer |
| Needs | Breadth, correctness, access rules per team | An answer in well under a second, many at once, and never another tenant's rows |
| Runs on | Spark through the SQL endpoint (Kyuubi), as today | A serving engine, reached directly and not through Kyuubi |
| Reads | Gold and marts | A new `serving` namespace: tables already shaped and sorted per merchant or buyer |
| Guarded by | Ranger (section 11) | An API in front of the engine, which adds the merchant or buyer to every query |

No Reflections or other engine-side copies are planned: the serving tables are the pre-computed answer, built by dbt like the marts.

### 12.2 The serving engine: Dremio was tried, and its free edition cannot do it

Tried on 2026-11-28 in a separate, throwaway Compose project (Dremio 26.0.5, the newest open-source image), against this catalog and storage:

| Route | Result |
|---|---|
| Add Polaris as a catalog source | Not possible. The free edition offers 24 source types and none is an Iceberg REST catalog; Dremio's documentation marks that source "Enterprise". The plugin code is in the image, but the source type is not registered. |
| Read the table folders straight from storage | Dremio connects and sees the folders, then fails with "Failed to get iceberg metadata". It reads only the older folder-based table layout (a `version-hint.text` file), which tables written through a catalog do not have. |

Two things from the trial hold for any engine. RustFS can issue a storage key that reads only chosen folders, and Polaris can issue an account that sees only chosen namespaces; both were created and checked. And Dremio's own start script asks for at least 4 GB; idle, with a few queries run, it held 1.5 GiB.

The options from here:

| Option | Reads through Polaris | Fits "many short queries" | Cost |
|---|---|---|---|
| **StarRocks** (open source, 4.1) | By its documentation, yes: it has a Polaris example, and takes the catalog's short-lived storage credentials since 4.0. Not tried yet | It is built for this | A new engine; memory to be measured |
| Dremio Enterprise | Yes, by its documentation | Good for tens of users; less proven for hundreds of queries a second | Needs a licence |
| Dremio free edition with Nessie in place of Polaris | Yes | As above | Replaces the catalog, and with it the accounts and storage credentials of section 4 |
| Trino (open source) | Yes | No: it is built for large queries, not many small ones | |

**StarRocks was then chosen, and works.** On 2026-11-28 StarRocks 4.1.8 was added to the running stack as the optional group `starrocks`, as a query engine only: it stores no data and reads the Iceberg tables through an external catalog on Polaris. Checked on the shop's gold and marts tables:

- It reads through Polaris with an account limited to the `gold`, `marts` and `serving` namespaces, and reads the files with the short-lived credentials Polaris hands out. It holds no storage key. A query on a silver table is refused by Polaris, and a write is refused by StarRocks, whose application user has `SELECT` only.
- A query that returns 30 rows of a small mart takes about 150 ms from end to end when it runs alone: about 10 ms to plan, about 50 ms to prepare and send the plan, about 50 ms to run, most of that opening the file on RustFS.
- How many queries it sustains depends heavily on what else the laptop is doing. The same small query, sent by 50 clients at once: about 52 a second at about one second each while ingestion, maintenance and a dbt run were all under way; about 455 a second at about 110 ms each with the pipelines stopped (and 35 ms alone, 50 ms with 20 clients). Each query also makes StarRocks report scan metrics to Polaris, one call per query, which can probably be switched off. The proper measurement, on the dashboard's own questions and in both conditions, is part of step 5.

### 12.3 The source: a marketplace

Modelled on how Shopee and Lazada work, from what a seller sees in their seller centre and a buyer in the app. 58 tables in place of 27.

| Area | Tables | What it models |
|---|---|---|
| Markets and platform settings (7) | `markets`, `exchange_rates`, `categories`, `brands`, `logistics_channels`, `payment_methods`, `commission_rates` | Six country sites (Indonesia, Vietnam, Thailand, Philippines, Malaysia, Singapore), each with its currency, carriers, payment methods and tax. A three-level category tree. Commission by category and kind of shop |
| Accounts (6) | `users`, `user_addresses`, `shops`, `shop_staff`, `shop_status_history`, `shop_follows` | One account can buy and can own a shop. Shops are standard, preferred or mall (official brand stores), local or cross-border, and go through review, verification, holiday mode and suspension |
| Catalogue (4) | `products`, `product_variants`, `product_price_history`, `product_status_history` | A product belongs to a shop and is sold as variants (colour, size), each with its own price and stock. Listings are reviewed, delisted by the seller or banned by the platform |
| Inventory (3) | `fulfilment_centres`, `inventory_levels`, `inventory_movements` | Stock held by the seller or in the platform's warehouses (fulfilled by the platform) |
| Promotions (8) | `platform_campaigns`, `campaign_products`, `shop_promotions`, `shop_promotion_items`, `vouchers`, `voucher_claims`, `order_vouchers`, `coin_transactions` | Double-day sales (9.9, 11.11, 12.12) and payday sales that shops enrol products in; sellers' own discounts and bundle deals; platform, shop and free-shipping vouchers that are claimed, then used; loyalty coins earned and spent |
| Advertising (6) | `ad_campaigns`, `ads`, `ad_keywords`, `ad_clicks`, `ad_daily_stats`, `ad_credit_transactions` | Search ads bid on keywords and discovery ads, paid per click from prepaid ad credit. Results per day: impressions, clicks, spend, orders and sales within 7 days of a click |
| Affiliates and live (3) | `affiliates`, `affiliate_conversions`, `live_sessions` | Creators who earn commission on orders from their links; live-stream selling sessions |
| Selling (9) | `carts`, `cart_items`, `checkouts`, `orders`, `order_items`, `order_status_history`, `payments`, `refunds`, `product_daily_traffic` | One checkout across several shops becomes one order per shop. Each order goes from unpaid to to-ship, shipped, delivered and completed, or is cancelled. Traffic per product and day (impressions, views, visitors, add-to-carts), as the platform's tracking service reports it |
| Fulfilment (4) | `shipments`, `shipment_tracking_events`, `returns`, `return_items` | One parcel per order with its scans from pickup to delivery; failed cash-on-delivery parcels returned to the sender; return and refund requests with reasons, seller responses and disputes |
| Money (3) | `order_settlements`, `shop_wallet_transactions`, `shop_withdrawals` | Escrow: the platform holds the buyer's money until the order completes, then credits the shop's wallet with what is left after commission, service and payment fees, shipping and the discounts the seller paid for. Sellers withdraw to their bank |
| Trust and service (5) | `product_reviews`, `chat_conversations`, `support_tickets`, `shop_penalty_points`, `search_keyword_daily` | Ratings with seller replies; buyer-to-seller chat with response times; tickets to the platform; penalty points for late shipment, cancellations and banned listings; what buyers search for, per market and day |

Gone: `suppliers`, `purchase_orders`, `purchase_order_items` (the platform does not buy stock), and `warehouses`, `customers` and `promotions` under those names.

**What the generated data has to get right.** A realistic schema with flat random data would not look like a marketplace. The seed and the simulator reproduce these:

- **The calendar.** Double-day sales several times the size of a normal day, payday peaks on the 15th and at the end of the month, evenings busier than mornings.
- **Long tails.** A few percent of shops make half the sales; most products sell rarely; a few buyers order every week.
- **The order life cycle and its clocks.** Unpaid orders cancel themselves after a day or two. Each product has days-to-ship; later is a late shipment and counts against the shop. Orders complete when the buyer confirms or after a few days.
- **Cash on delivery.** Common in Vietnam, the Philippines and Indonesia and rare in Singapore; paid at the door; a share is refused and travels back.
- **Who pays for a discount.** Seller discount, shop voucher, platform voucher, free-shipping voucher and coins stack on one order, and the settlement returns the platform's share to the seller.
- **The settlement adds up.** For every completed order: what the buyer paid, less fees and seller-funded discounts, plus platform subsidies, equals what reaches the wallet; the wallet's balance equals its transactions.
- **Advertising behaves like advertising.** Spend comes out of prepaid credit, click-through and conversion rates sit in plausible ranges, return on ad spend varies widely between shops, and search ads convert better than discovery ads.
- **The funnel.** Views exceed add-to-carts exceed orders, product by product and day by day.
- **Markets differ.** Currency, basket size, carriers, delivery times, payment mix and tax; cross-border parcels take longer.

Size at `SEED_SCALE=1`: about 6,000 shops, 400,000 users, 180,000 products with 420,000 variants, 1 million checkouts making 1.3 million orders, 2.5 million ad clicks, and 25 to 30 million rows in all. That is about twice today's, because parcel scans and status changes are kept row by row. The first load is expected to take about twice as long; to be measured.

Not modelled row by row: page views, searches and ad impressions. A real platform takes those from an event stream, billions a day, and no operational database holds them. They appear here as the daily counts the tracking service would publish. Ingesting a sampled event stream through Kafka is a possible later step.

### 12.4 The models

**Silver** as today: one table per source table, built by Spark from `sources.yml`. The large, fast-changing tables (orders, order lines, status history, parcel scans, payments, settlements, wallet, carts, ad clicks) come by CDC; the rest by batch.

**Gold** is the shared dimensional model. Amounts are kept in the market's currency and also in US dollars at the day's rate, so that markets can be added up.

| | Models |
|---|---|
| Dimensions | dates, markets, users, shops, products, variants, categories, brands, logistics channels, payment methods, fulfilment centres, vouchers, platform campaigns, ad campaigns, affiliates |
| Facts | checkouts, orders, order lines, order status changes, payments, refunds, settlements, wallet transactions, withdrawals, shipments, parcel scans, returns, carts, inventory levels and movements, voucher claims and uses, coins, ad clicks, daily ad results, affiliate conversions, live sessions, daily product traffic, reviews, chats, tickets, penalty points |

**Marts**, for the platform's teams:

| For | Questions |
|---|---|
| Commercial | Gross and net merchandise value by market, category and shop type; take rate; order funnel from checkout to completion; campaign days against normal days |
| Sellers | Seller cohorts and activation, shop health (late shipment, non-fulfilment, chat response, rating), penalty tiers, concentration of sales |
| Buyers | Cohort retention, new against repeat, basket size, voucher and coin use, cash-on-delivery refusal |
| Marketing | What vouchers cost and brought in, by who paid for them; affiliate and live-stream sales |
| Advertising | Ad revenue, advertisers as a share of shops, click and conversion rates, return on ad spend by category |
| Logistics | Time to ship and to deliver by channel and market, failed deliveries, returns by reason |
| Finance | Revenue by fee type, escrow held, settlements against payments, wallet balances and withdrawals, everything in dollars |
| Service | Ticket volumes and resolution times, review ratings, disputes |

**Serving**, a new layer for merchants and buyers. Each table has the shop or the buyer as its first key and is stored sorted by it, so that a question about one shop reads a few files. It mirrors what a seller centre and a buyer's account page show:

| For | Tables | Answers |
|---|---|---|
| A shop | `shop_overview`, `shop_sales_daily`, `shop_product_daily`, `shop_traffic_daily`, `shop_ads_daily`, `shop_operations_daily`, `shop_stock_alerts`, `shop_wallet_daily`, `shop_ratings` | Sales, orders and buyers today, this week and this month. Visitors and conversion. Best and worst products. What advertising cost and returned. Late shipments, cancellations and chat response against the platform's thresholds. What is about to run out. Money in escrow, in the wallet and withdrawn |
| A buyer | `buyer_overview`, `buyer_monthly_spend`, `buyer_category_spend` | What I ordered and spent, on what, month by month; what vouchers, free shipping and coins saved me |

They are as fresh as the dbt run that builds them: an hour, as today.

### 12.5 How a merchant's question is answered

```
 seller or buyer ───► analytics API ───► serving engine ───► Polaris, RustFS
   logged in to        a fixed set of     reads the
   the marketplace     questions; adds    serving namespace
                       the shop or the    only
                       buyer to each one
```

The engine is never exposed to sellers or buyers. A small API in front of it knows who is asking and puts that shop or buyer into every query, so that isolation does not depend on anyone writing the right `WHERE`. The engine's catalog account can read `serving` and nothing else, so even a mistake in the API cannot reach the platform's own tables. The API is a few endpoints and a load test that reports response times at a chosen number of simultaneous users. It is not a product.

### 12.6 Memory

Measured on 2026-11-28 on the stack of section 10 without a component since removed, for 19 minutes that held a batch load, a CDC load, the nightly maintenance and a full dbt run, sampled every 20 seconds.

| | With it (section 10.6) | Without it |
|---|---|---|
| Containers, between runs | 8.5 GiB | 5.4 to 6.5 GiB, depending on whether the SQL endpoint's Spark application is up |
| Containers, peak | 10.7 GiB | 7.5 GiB |
| Least memory the VM had free | none: it ran out twice (section 10.9) | 3.5 GiB |
| Swap in use at the worst moment | all 1 GiB | none |
| Out-of-memory kills | 2 in a day | 0 |

The largest containers at the peak: the SQL endpoint 1.8 GiB, the Spark worker 1.6, the Airflow scheduler 1.2 (2.0 at most, while it runs a Spark driver). The SQL endpoint's Spark application reached 1.64 GB after a full dbt run with `MALLOC_ARENA_MAX=2`, against 2.0 GB before; it still holds well over its 1 GB heap.

That leaves about 3.5 GiB at the worst moment for what is added:

| Added | Measured | Note |
|---|---|---|
| StarRocks | 1.0 GiB idle, 1.8 GiB while 50 clients queried it | Frontend heap capped at 1 GB, backend at 2 GB, container at 4 GB |
| The insights app | to be measured | A small Python process |
| Ranger (section 11) | not measured | Estimated at about 1 GB. With StarRocks running, Ranger and the pipelines together would leave little or nothing free; to be measured before it is built |

The marketplace is about twice the size of the shop. The Spark jobs' memory is set by the executor's 1 GB heap, not by the data, so the peak should not grow in proportion; to be confirmed at full size.

### 12.7 Order of work

The whole is several times the size of v2 and is built in slices. Each slice ends with something that runs.

| # | Step | Done when |
|---|---|---|
| 1 | Try the serving engine in a throwaway Compose project against sample tables: reads through Polaris, memory, response times with 50 simultaneous users | It reads, and the numbers are written down. If it cannot, back to 12.2 |
| 2 | The source: schema with a description of every table and column, seed and traffic simulator. At 5% size first, then full | Consistency checks pass: order totals, settlements, wallet balances, stock, the funnel, and no event before its cause |
| 3 | Ingestion (`sources.yml`) and silver for all 58 tables | Row counts in silver match the source |
| 4 | Gold and marts, by area: commerce and fulfilment first, then money, then promotions and advertising, then trust and service | dbt builds and its tests pass at full size; totals reconcile with the source |
| 5 | The `serving` namespace, the engine, the API and the load test | A shop's dashboard questions return within a target set from step 1's numbers |
| 6 | Access rules for the platform's teams with Ranger (section 11), rewritten for these tables | Section 11.5 |
| 7 | README | |

### 12.8 Decisions taken

Approved on 2026-11-28 ("yeah", with the instruction to make it as realistic as possible). Where no answer was given, the recommendation stands until changed.

| # | Question | Decision |
|---|---|---|
| 1 | The serving engine | StarRocks, subject to the trial of step 1 |
| 2 | Replace the shop, or keep it beside the marketplace? | Replace |
| 3 | The source's name in the lakehouse | `marketplace` |
| 4 | Size | As in 12.3, about twice today's |
| 5 | The API and load test of 12.5 | Built |
| 6 | Ranger before or after the marketplace model? | After |


### 12.9 Build record

Kept current while the build is under way, so that it can be picked up at any point. State on 2026-11-29, with the whole stack stopped (`docker compose stop`, all data kept).

| Part | State |
|---|---|
| The running stack | The marketplace at full size (`SEED_SCALE=1`, 35.7 million rows), with `COMPOSE_PROFILES=airflow,cdc,starrocks`: no simulator. The DAGs are unpaused, so they run as soon as the stack is started |
| Source schema and seed | 58 tables, every table and column described. The seed is final: 35.7 million rows in about 4 minutes; 118 checks in `postgres/prod/checks.sql` pass at 5% and full size |
| Traffic simulator | **Not written.** `scripts/traffic.sql` is still the shop's and the `traffic` group is off. The rewrite was started and cut off by the usage limit before anything was saved. Until it exists the source does not change after seeding |
| Ingestion | All 58 tables load. First load at full size: batch 7.0 min, CDC 13.3 min. Silver matched the source row for row at 5% |
| CDC incident | During the first full-size load Postgres dropped the replication slot (`wal_removed`): the load wrote more log than `max_slot_wal_keep_size` (2 GB) let the idle slot hold back, and 33 CDC runs failed overnight. Fixed with a heartbeat table in the publication that the connector updates every minute (`heartbeat.action.query`), and the cap raised to 4 GB. Recovery: connector stopped, offsets reset, slot dropped and recreated. Proved: the slot moves past 109 MB of unrelated log within a minute. Not yet proved: a full `ingest_marketplace_cdc` run through Airflow after the fix. A `vacuumdb --jobs 4` during the recovery took the source database to its 2 GB limit and one worker crashed; Postgres recovered on its own. The seed does not vacuum |
| dbt | 121 models (57 gold, 51 marts, 13 serving), 1,549 described columns, 480 tests. All pass at 5% (8.5 min). First full-size `transform_gold`: 36 min, with `buyer_overview` failing once, not looked into. `transform_marts_daily` has not run at full size |
| Layout | Month partitions on 21 facts, sorted by market and shop or user inside each month; everything else sorted by key. Confirmed on the files |
| StarRocks | Running as the group `starrocks`, capped at 3 GB. Background statistics are off (they analysed every table after each dbt rebuild and kept the CPU busy), and so is the per-query metrics report to Polaris. Start-up moved into `starrocks/start.sh`, which handles the root password across restarts (the image's own start-up gave up once a password was set and the container restarted in a loop) |
| Insights app | In Compose as `insights` (http://localhost:8090). Each question is one statement on one table. Default period 7 days, with 30, 90 or a date range. The range was first reported to send the page back to the shop picker; the cause was most likely a browser running a cached copy of the old script, and the script and stylesheet are now always revalidated and versioned. Not yet checked in a browser |
| Measurements at full size | Memory during the first load: containers 8.9 GB at most, at least 2.3 GB free in the VM, swap nearly full, no kills. Dashboard, pipelines paused: about 360 questions a second at 25 sellers at once straight to StarRocks (median 60 ms, 95th percentile 130 ms), about 320 a second at 10 through the API (28 ms, 55 ms); saturated beyond 25. The user then asked for no further load tests |
| README | Rewritten for the marketplace on 2026-11-29 |

Left to do, in order: confirm a CDC run through Airflow; look into `buyer_overview`; write the simulator; time routine runs at full size; Ranger (section 11, rules rewritten for these tables); the optional Kyuubi route to StarRocks for internal SQL users.

### 12.10 Marts named by department

Approved and applied on 2026-12-28: all 51 marts are built under these names, and the 20 old tables are dropped. The layers stay three, each with one purpose:

| Layer | For | Built from | Names |
|---|---|---|---|
| Gold | The standard facts and dimensions, shared by everyone | Silver | `fct_`, `dim_` |
| Marts | Ready-made tables for the marketplace's own teams | Gold as a rule; silver where gold does not hold what is needed | The department first |
| Serving | Customer-facing: what a shop or a buyer sees in an application | Gold | `shop_`, `buyer_` |

45 of the 51 marts change their name; what is in them does not change.

| Department | Prefix | Marts |
|---|---|---|
| Commercial (10) | `commercial_` | `commercial_kpi_daily`, `commercial_market_summary_monthly`, `commercial_executive_summary_monthly`, `commercial_order_funnel_daily`, `commercial_traffic_funnel_daily`, `commercial_category_performance`, `commercial_brand_performance`, `commercial_product_performance`, `commercial_cancellation_analysis`, `commercial_search_trends_weekly` |
| Seller management (9) | `seller_` | `seller_shop_health`, `seller_cohorts`, `seller_concentration`, `seller_onboarding_funnel`, `seller_listing_moderation`, `seller_shop_type_performance`, `seller_cross_border_performance`, `seller_fulfilment_sla`, `seller_chat_response_performance` |
| Growth (6) | `growth_` | `growth_users_daily`, `growth_new_vs_returning_daily`, `growth_buyer_segments`, `growth_buyer_cohort_retention`, `growth_buyer_lifetime_value`, `growth_cart_abandonment` |
| Marketing (9) | `marketing_` | `marketing_campaign_performance`, `marketing_voucher_performance`, `marketing_voucher_funnel`, `marketing_coin_economy_monthly`, `marketing_shop_promotion_performance`, `marketing_price_change_activity`, `marketing_affiliate_performance`, `marketing_affiliate_leaderboard`, `marketing_live_performance` |
| Advertising (3) | `ads_` | `ads_performance_daily`, `ads_advertiser_summary`, `ads_keyword_performance` |
| Logistics, stock and returns (5) | `logistics_` | `logistics_performance`, `logistics_returns_by_reason`, `logistics_dispute_analysis`, `logistics_inventory_health`, `logistics_fulfilment_centre_activity` |
| Finance (7) | `finance_` | `finance_revenue_daily`, `finance_settlement_reconciliation`, `finance_seller_payouts_monthly`, `finance_shipping_subsidy`, `finance_payment_method_mix`, `finance_payment_failure_analysis`, `finance_cod_performance` |
| Customer support (2) | `support_` | `support_overview_weekly`, `support_ratings_summary` |

Steps: rename the model files and their entries in `_marts__models.yml`; update the DAG's text, the README; build the marts under the new names; compare row counts with the old tables, then drop the old ones. Gold, serving and the dashboard are not touched: no mart is read by another model.

### 12.11 Using less: gold only when needed, and only the months that changed

Approved on 2026-12-28 ("help me try to implement all the optimization", then "optimize aggressively without compromising accuracy"). The rule taken from the second sentence: a table that is made cheaper has to match a full rebuild row for row, and no test is dropped.

**Where the time went.** Two full-size gold runs of 2026-11-29, 36 and 40 minutes each, from the Airflow logs. The second started after an ingestion that had found nothing new.

| Part of a run | First run | Second run |
|---|---|---|
| Building the models | 21.3 min | 23.5 min |
| Tests, and dbt looking up what exists | 7.3 min | 8.7 min |
| Starting and stopping dbt, once per task | 7.8 min | 8.0 min |

**What changes**

| # | Change | How |
|---|---|---|
| 1 | CDC loads run at :25 and :55 instead of every 10 minutes | Gold is built from the batch loads, so the loads in between did not make anything fresher |
| 2 | The source database and Spark no longer start when only the dashboard is wanted | Compose groups `source` and `spark`; `make up-dashboard`, `make dags-pause`. The list of services was checked; the group has not been started on its own yet |
| 3 | Gold is built at most every two hours, and only when it would change | The silver build notes when it last changed a table. After a batch load, `transform_gold` starts if that is later than the last gold build, or if a new day has begun at UTC+7 |
| 4 | 25 tables replace only the months that can have changed | 15 facts, 4 marts and 6 serving tables. Each names what its rows depend on; the run starts at the earliest month a change can have touched. A change to the table's SQL, or to a model it reads from, is noticed and rebuilds it in full |
| 5 | Gold is one dbt process that builds five models at a time | It was a process per model, 86 times per run, and 40% of the task time went into starting and stopping them. The task `dbt_build` retries only what failed |
| 6 | The nightly marts are built five at a time | One slot each of the Airflow pool `spark`; gold and every Spark job take all five |
| 7 | 11 more marts are built once a night | They hold monthly totals only, which a few hours of new data hardly move |
| 8 | 36 checks per gold run instead of 351 | The checks took almost half of the work. One query per critical table stays (`one_row_per`): no row is repeated, no key or date is empty. The user's decision: an unexpected status or an empty value elsewhere is no longer noticed |
| 9 | The 28 tests that only warn run once a night, in one task | They check that every user, shop or product a fact names is in its dimension, and cannot stop a run |
| 10 | Tables are no longer sorted by a calculated time | The final `ORDER BY` of 23 models converted time zones again for every comparison of two rows. `fct_order_status_changes` went from 459 to 72 seconds. `dbt/tests/model_conventions.sql` warns if it comes back |
| 11 | All dbt queries share one Spark session | Kyuubi opened one per query and never let go: 701 were left after a run, its heap was full, and every query slowed down |
| 12 | No scan statistics sent to Polaris | `rest-metrics-reporting-enabled` in `spark/conf/spark-defaults.conf`. Iceberg starts a thread for them in every session and never ends it |
| 13 | Spark has 4 cores and one executor of 1.5 GB; StarRocks is held to 2 cores | `.env`, `spark/conf/spark-defaults.conf`, `compose/serving.yml` |
| 14 | DataHub removed | No longer wanted |
| 15 | Airflow reads its DAG files every five minutes, not every minute | Reading them kept a quarter of a CPU core busy all day |
| 16 | The simulator runs a round every 60 seconds instead of 15 | `TRAFFIC_INTERVAL_SECONDS` |

**The result.** One gold run on 2026-12-28, at full size:

| | Time |
|---|---|
| Before, everything rebuilt, one model at a time | 40 min |
| Incremental tables, three models at a time | 26 min |
| One dbt process, five at a time | 26.1 min |
| With 36 checks instead of 351, and `shop_sales_daily` incremental | 14.8 min |

The third run shared the machine with dashboard tests for eight minutes and still ran 351 checks, so it says little about the single process on its own. The last one had the machine to itself and is the time to expect. Spark's four cores were 89% busy in it: from here on only less work makes it faster, not more models at a time.

**Not verified.** The incremental tables were not compared row by row with a full rebuild; the comparison was dropped on 2026-12-28 at the user's request. `make run-dbt ARGS=--full-refresh` rebuilds everything if there is ever a doubt.

**Decisions**

| Question | Decision |
|---|---|
| One dbt process for the whole gold run | Yes, as a plain task that runs dbt. Not Cosmos's watcher mode, which keeps a small task per model: about 170 of them, each 8 to 10 seconds of loading. The price is that Airflow shows one task, and the models are in its log |
| Skip tables whose inputs did not change | No. Shops, products and users change with every load, so only about 8 tiny tables could ever be skipped, to save a few seconds |
| Which tables become incremental | Those where it pays, whatever their size, that have a date in their key. Moving windows, rankings and tables without a date are always rebuilt in full |
| Teach dbt that every table is an Iceberg table, to save it a query per table at every start | No. It was written, then checked on the running system: with Spark 4.1 dbt already asks once per schema, so there was nothing to save |
| Change files under `dbt/` while a gold run is under way | No. It makes Airflow list the dbt models again, which took 21 seconds per DAG on the busy machine against a limit of 30 seconds for the whole file; `transform_gold` was out of service for about 90 seconds on 2026-12-28. No task failed |
| Whole months or single rows | Whole months. The layout of 12.9 (one partition per month, sorted inside) stays as it is, and deleted rows disappear with their month |
| Smaller memory limits | No. The SQL endpoint already runs out of heap at times; taking memory away would cost more in retries |

## 13. v5: insights for sellers, buyers and the marketplace's own teams

**Proposed and approved on 2026-12-28, with the recommendations of 13.8. Built so far: the two StarRocks users of 13.2, the internal page of 13.3 (53 cards on 46 marts), and steps 1 to 3 of 13.7: the seller page in six tabs and the buyer page, both on the tables that exist. The three pages share one look, a sidebar and plain black and white controls in the manner of the ChatGPT app, at the user's request. The internal page's card totals have not been compared with gold yet. Next: the ten serving tables of 13.6 and the sections that need them.**

### 13.1 Where the app stands

The insights app (`apps/insights`) has one page, for sellers. It reads the nine shop tables of `serving`. The three buyer tables have API endpoints and no page. The 51 marts are not shown anywhere.

| Who | Today | Proposed |
|---|---|---|
| Sellers | One long page, 9 sections | Six tabs: the 9 sections and 7 new ones |
| Buyers | Endpoints only | A page of their own |
| The marketplace's teams | Nothing; SQL only | A page of their own with nine tabs, one per department and an overview, on 46 of the 51 marts |

### 13.2 Three pages, one service

| | Sellers and buyers | Internal |
|---|---|---|
| Address | http://localhost:8090, sellers at `/seller`, buyers at `/buyer` | The same, at `/internal` |
| Compose service | `insights` | The same |
| StarRocks user | `insights_external`: reads `serving` only | `insights_internal`: reads `gold` and `marts` |

Sellers and buyers get separate pages and separate endpoints, with no link from one to the other. Existing links (`/?shop=4653`) keep working. On 2026-12-28 the user asked for one address, with a front page at `/`, and then for one service in place of the three this had become (two apps and an nginx in front): one container serves all three pages.

**Why two StarRocks users.** What sellers and buyers ask must not be able to read anything but `serving` (section 12.5), and the internal page needs `marts`. So each has a user and a connection pool of its own inside the one service. The process does hold both passwords, which is fine for a playground; for real customers the internal page belongs in a service of its own again, and `internal.main` is kept separate enough for that. `insights_internal` was given `gold` as well on 2026-12-28, at the user's request; `gold.dim_users` holds names, emails and phone numbers, and the internal page shows none of them. Both users were set up on 2026-12-28, at the user's request, ahead of the rest of this section; `insights_external` was called `app` before. Sellers and buyers share one: a database user cannot tell one shop or buyer from another, the API does that.

There is still no login on any page. The pickers stand in for one, and the port is bound to this machine only. Shared beyond it, the internal page needs a login first.

### 13.3 The internal page

Filters: one market or all six, and the period. Amounts are in US dollars. Tabs ask their questions when they are opened, not before.

| Tab | Shows | Marts |
|---|---|---|
| Overview | Sales, orders, buyers, average order and revenue against the period before; the trend; markets side by side; growth and take rate by month | `commercial_kpi_daily`, `commercial_executive_summary_monthly` |
| Commercial | Order and traffic funnels, categories, brands, best products, why orders are cancelled, what buyers search for | The other `commercial_` marts except `commercial_market_summary_monthly` |
| Growth | Sign-ups and how many buy, new against returning, buyer segments, retention by cohort, lifetime value, abandoned carts | All 6 `growth_` marts |
| Sellers | Shops by standing and the ones that need attention, onboarding, concentration of sales, cohorts, shipping and chat service, moderation, kinds of shop | The `seller_` marts except `seller_cross_border_performance` |
| Marketing | Campaigns, what vouchers cost and brought in, affiliates, live selling, coins | 6 of the 9 `marketing_` marts |
| Advertising | Spend and return by kind of campaign, top advertisers, keywords | All 3 `ads_` marts |
| Logistics | Carriers, returns by reason, disputes, stock, fulfilment centres | All 5 `logistics_` marts |
| Finance | Revenue by kind of fee, the settlement control, payouts to sellers, shipping subsidy, payment methods and failures, cash on delivery | All 7 `finance_` marts |
| Support | Tickets and time to resolve, ratings | Both `support_` marts |

Left out: `commercial_market_summary_monthly` (the overview has it by day), `seller_cross_border_performance`, `marketing_price_change_activity`, `marketing_shop_promotion_performance` and `marketing_voucher_funnel`. Each can be added later as one more card.

Two rules for correct figures:

- A rate over several months or markets is worked out from the counts, never by averaging the monthly rates. Where a mart holds only the average, it is weighted by volume.
- Buyers and shops are not added up over days or months, because the same buyer would count more than once. Such a figure is shown per day or per month.

Marts differ in grain (day, week, month, or the position now), and 37 of the 51 are built once a night; the other 14 are built with gold, at most every two hours. Each card says which day, week or month its data runs to.

### 13.4 The seller page

| Tab | Has today | New |
|---|---|---|
| Overview | Figures for today, 7 and 30 days; sales trend; stock alerts | **To do now**: orders to ship and those past their deadline, return requests waiting, products out of stock |
| Sales | Top products, traffic | **Where sales come from**: search, ads, campaigns, affiliates, live, other |
| Customers | Ratings | **New and returning buyers**, and how many buy again. Counts only, no names |
| Marketing | Advertising | **Vouchers**: claimed, used, what they cost and the sales they came with |
| Service | Operations health | **Returns by reason**; **compared with similar shops** |
| Money | Wallet | **Income and fees**: from sales to what was paid out, with commission, service and payment fees, shipping and vouchers |

"Similar shops" are those of the same kind in the same market, shown as the middle value of the group. Two of the 18 groups have fewer than 20 shops; they are compared with the whole market, so that no single shop can be guessed.

### 13.5 The buyer page

| Section | Needs |
|---|---|
| Orders on their way, with their status and expected date | New table |
| Order history, with returns and refunds | The same new table |
| Spending by month and category | Exists |
| What was saved, split into shop vouchers, platform vouchers, free shipping and coins | New columns on `buyer_monthly_spend` |
| Vouchers still to use, soonest to expire first | New table. Few at any time: 3,732 across all buyers today |
| Coins earned, spent and expired by month | New table |

The page shows no name, email, phone, address or tracking number. The picker finds a buyer by number.

### 13.6 New serving tables

Ten, all built from gold. The existing shop and buyer models took 20 to 95 seconds each in the gold run of 2026-12-28, which took 82 minutes in all, so only what has to be fresh joins that run.

| Built | Tables |
|---|---|
| With gold, at most every two hours | `shop_todo`, `shop_settlements_daily`, `shop_sales_sources_daily`, `buyer_orders`, `buyer_vouchers` |
| Once a night (tag `daily`) | `shop_customers_monthly`, `shop_returns_daily`, `shop_vouchers`, `shop_benchmarks`, `buyer_coins_monthly` |

`buyer_orders` is the large one: about 1.3 million rows, one per order. By the rule of 12.11 it would be split by month, but a buyer's history would then be read from a dozen files instead of one or two. Proposed: sorted by buyer, not split, and its build time measured.

### 13.7 Order of work

| # | Step | Needs | Done when |
|---|---|---|---|
| 1 | The StarRocks user for the internal page (done), the second service, the shared page frame with tabs | | Each user is refused the other's tables |
| 2 | The buyer page on the three tables that exist, and the seller page in tabs | 1 | Every present section still shows the same figures |
| 3 | The internal page | 1, and the marts under their new names (see below) | Each tab's totals match a query on gold |
| 4 | The ten serving tables, with descriptions and tests | No dbt run under way | Tests pass; totals match gold; build times written down |
| 5 | The new seller and buyer sections; the development stand-in and README | 4 | Checked in a browser: light, dark and phone width |

**What step 3 waits for.** At 15:13 on 2026-12-28 the lakehouse held 6 of the 51 marts under the names of 12.10, five of which never changed name, and 20 old tables still to be dropped. A run of `transform_gold` (14 marts) was under way and one of `transform_marts_daily` (37) was waiting behind it. Together they build all 51.

**What step 4 waits for.** Both of those runs. Adding models during a run makes Airflow list the project again in the middle of it (12.11).

No load test is planned; the last instruction on that was to run no more.

### 13.8 Decisions for you

| # | Question | Recommendation |
|---|---|---|
| 1 | The internal page: a service and user of its own, or a third page in the present app? | Its own |
| 2 | The internal page: 46 marts in nine tabs, or start with Overview, Commercial, Sellers and Finance? | All nine. The cards share one design, so the later tabs cost little |
| 3 | The ten new serving tables: all, or only what the present tables can show? | All. Without them the seller page gets tabs but nothing new in them, and the buyer page has no orders |
| 4 | Comparing a shop with similar shops | Yes, with the group size limit of 13.4 |

## 14. v6: ClickHouse instead of StarRocks

**Decided by the user and built on 2026-12-30.** ClickHouse 26.12 replaces StarRocks 4.1.8 as the serving engine, for the insights app and for the text-to-sql agent. As before, it stores no table and reads the gold, marts and serving tables through Polaris.

| Subject | With StarRocks | With ClickHouse |
|---|---|---|
| The agent's views | Iceberg views in `lakehouse.internal_mcp`, built through Spark by an account of their own in Polaris | ClickHouse views in its database `internal_mcp`, because ClickHouse cannot read Iceberg views |
| The agent's metrics | An adapter of our own for MetricFlow | MetricFlow's own support for ClickHouse |
| Accounts | Three that read; the writer was a Polaris account | Four ClickHouse users: three that read, and `internal_mcp_writer`, which can change the views in `internal_mcp` and nothing else |
| A new version of a table | Seen at once | Seen within a minute |
| Listing the lakehouse's tables | Works, one namespace at a time | Works for all namespaces together. It failed at first, because Polaris refused the list for `bronze` and `silver`; since 2026-12-30 ClickHouse's account sees the names of the tables there, and still cannot open them |

What was checked before the switch:

- **The insights app.** 364 requests, every endpoint and all 53 internal cards, on both engines: 352 answers were the same, 11 held the same rows in another order where the question sets none, and one build time differed by three seconds.
- **The agent.** Its 208 metrics and 59 example queries run. 56 examples gave the same answer and one the same rows in another order. One differs in the last digit of a rounded score. In the last, cart abandonment by platform, StarRocks was wrong: it left out 1 December.
- **Access.** Each user is refused the others' parts and every write.
- **Without the engine.** The app starts, answers 503 while ClickHouse is away or hangs, and recovers by itself.

**Speed.** Both engines were held to 2 cores and measured in turn, three rounds of the dashboard's own questions; the middle round is shown as StarRocks → ClickHouse.

| Sellers at once | Straight to the engine: questions per second | 95th percentile | Through the API: questions per second | 95th percentile |
|---|---|---|---|---|
| 1 | 23 → 66 | 92 → 23 ms | 18 → 53 | 102 → 36 ms |
| 10 | 58 → 116 | 305 → 160 ms | 59 → 74 | 383 → 478 ms |
| 50 | 58 → 78 | 1,714 → 1,131 ms | 24 → 111 | 3,280 → 902 ms |

The laptop was in use, so single runs differ by a factor of two to three; StarRocks was faster in one pair of 18. The agent's queries, sent two at a time, became a little slower: the middle example took 0.51 s instead of 0.38 s, and the middle metric 0.09 s instead of 0.05 s. One metric is much slower: `coins_outstanding` takes about 12 s, where StarRocks took under 1 s.
