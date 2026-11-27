# E2E Data Platform — Design and Build Record

Status: **built and verified**. Sections 1 to 9 record v1 (2026-11-24): its design, the decisions behind it, and what was measured. [Section 10](#10-v2-a-larger-shop) records v2 (2026-11-27): a source the size of a medium retailer, a full dimensional model and a catalog that explains it. Where the two differ, section 10 is current. To run the platform, see [README.md](README.md). One item is open: whether the stack now has enough memory headroom to run all day (section 10.9).

## 1. What we are building

An open lakehouse platform that runs from one `docker compose` project:

- **Lakehouse:** Iceberg tables, catalogued by Polaris, stored in RustFS, processed by Spark.
- **Orchestration:** Airflow schedules every pipeline.
- **Data management:** DataHub holds the catalog and lineage.
- **Transformation:** Spark builds bronze and silver; dbt builds gold and specialized datasets.
- **Two Postgres instances:** one for application metadata (Polaris, Airflow, DataHub), one as the production source.
- **Two ingestion methods from the production source:** incremental batch and CDC.

v1 is done when a row changed in the production Postgres shows up in a gold table without manual steps, and DataHub shows the lineage from the source table to that gold table.

## 2. Architecture

```
 postgres-prod ──JDBC, by watermark──────────► Spark batch job ──────┐
 (source OLTP)                                                       ├─► BRONZE ─► Spark merge ─► SILVER ─► dbt ─► GOLD + MARTS
      └──WAL──► Debezium ──► Kafka ──► Spark Structured Streaming ───┘

 Table format: Iceberg        Catalog: Polaris (Iceberg REST)        Files: RustFS (S3 API)

 Airflow     runs all of the above on a schedule, plus dbt, DataHub ingestion and table maintenance
 DataHub     reads Postgres, Polaris, dbt artifacts and Airflow runs to build the catalog and lineage
 postgres-meta   one instance, three databases: polaris, airflow, datahub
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
| DataHub | 1.9.1 | With OpenSearch 2.19.x, as in DataHub's own quickstart |
| dbt-core / dbt-spark | 1.12.7 / 1.11.1 | Connects through Kyuubi |
| Apache Kyuubi | 1.12.0 | SQL endpoint (JDBC) in front of Spark |
| Apache Kafka | 4.2.x | The Kafka line DataHub 1.9 ships with; one broker shared by DataHub and CDC |
| Debezium (Kafka Connect) | 3.7.1 | Postgres connector, `pgoutput` |
| PostgreSQL | 18.x | Not 19.0: released weeks ago, and Debezium support for it is unverified |

## 4. Design decisions

**Deployment.** Docker Compose. The core services (both Postgres instances, RustFS, Polaris, Spark) always start; `airflow`, `cdc` and `datahub` are profiles, so a subset can run on a small machine. Kubernetes is out of scope for v1.

**Shared services.** Anything two components need runs once:

- `postgres-meta` holds the metadata databases for Polaris, Airflow and DataHub. DataHub's default MySQL is dropped.
- One Kafka broker (KRaft, no ZooKeeper) carries both DataHub's metadata events and the CDC topics.
- DataHub uses the schema registry built into its own backend, and Debezium writes JSON, so there is no separate schema registry.
- Airflow uses LocalExecutor, so there is no Redis and no Celery workers.
- RustFS is the only object store.

**Spark topology.** A standalone cluster (master and one worker), plus Apache Kyuubi as the SQL endpoint that dbt and SQL clients connect to over JDBC. Kyuubi runs the queries on a Spark application it starts on the cluster. It replaced Spark's own Thrift Server, which cannot list the lakehouse catalog's tables to clients. Airflow runs `spark-submit` in client mode against the cluster, so each job gets its own driver and executor. That application releases its executor when no query is running and stops entirely after 30 idle minutes.

The Spark and Airflow images share one jar set and one Python minor version (3.12). The stock Spark image ships Python 3.10, which would break Python UDFs submitted from Airflow.

**Resource limits.**

- Every container gets a memory limit and every JVM an explicit heap cap. The defaults are large: Kafka takes a 1 GB heap and Kafka Connect up to 2 GB.
- Airflow starts 4 task worker processes instead of the default 32, which it creates at boot whether or not tasks are running.
- Airflow runs without the triggerer. Only deferrable operators need it, and no DAG here uses one.
- All Spark work goes through one Airflow pool with a single slot, so ingestion, dbt and maintenance never run at the same time and only one executor is alive at once.
- DataHub runs without its actions container, which exists to run ingestion started from the UI; Airflow runs ingestion here. OpenSearch gets a 512 MB heap instead of 1 GB, and the frontend 384 MB instead of 512 MB.
- DataHub is its own profile, so stopping it frees its memory without touching the pipelines.
- The SQL endpoint's Spark application returns unused heap when idle and stops after 30 minutes without a connection.
- Setup containers (bucket, catalog, migrations) exit when they finish.

**Storage credentials.** Polaris vends short-lived, table-scoped S3 credentials to Spark. Polaris's own RustFS guide runs this way, so Spark, dbt and DataHub never hold the RustFS root keys.

**Catalog access.** One Polaris principal per service with its own role: `svc_engine` (read-write) for Spark and dbt, `svc_reader` (read-only) for DataHub. Their credentials are generated into `.env` and applied by the setup script.

**Config-driven ingestion.** One YAML file lists every source table with its primary key and method. Adding a table means adding a few lines, not writing a job.

**Choosing a method.** Batch is the default: it is quick to get working and easy to debug. CDC is for large tables that change often, tables where deletes matter, and tables with no reliable `updated_at`.

**Batch incremental.** Spark reads rows whose `updated_at` is past the last loaded value, with a short overlap for late commits, and inserts only row versions bronze does not have yet. Re-running a load never duplicates data. This method cannot see hard deletes.

**Batch full reload.** A batch table with no watermark column is read in full each run and compared with its last known state. Changed rows are appended, and rows that disappeared are recorded as deletes. Suitable for small tables only.

**CDC.** Debezium reads the Postgres WAL into Kafka, one topic per table. A Spark Structured Streaming job appends the change events to bronze. Silver applies them in log order, including deletes. A table added later is backfilled on request (`make cdc-snapshot`).

**Silver merge.** One Spark job for both methods: take the bronze rows newer than what silver holds, keep the latest version per key, `MERGE` into silver.

**dbt.** Runs inside the Airflow image in its own virtualenv, so its dependencies cannot conflict with Airflow's. Sources are the silver tables. Staging models are ephemeral, so they create nothing in the lakehouse. Models carry tests (unique, not-null, relationships, accepted values). Cosmos renders the project in Airflow as one task per model and per test group, so a failure is visible and retryable on its own.

**DataHub.** Airflow runs ingestion recipes for the production Postgres, the Polaris catalog, dbt artifacts and Kafka. A small script derives the Postgres → bronze → silver lineage from the ingestion config, table by table; dbt reports silver → gold → marts. The DataHub Airflow plugin records DAGs, tasks and their runs.

**Table maintenance.** A daily DAG compacts small files and expires old snapshots; streaming writes need this.

**Secrets.** All credentials live in `.env`, which is gitignored. `.env.example` is committed.

## 5. Build phases

Each phase ended with the check in the last column, and all nine passed. As a final check, every volume and the `.env` were deleted and the platform was rebuilt with `make up` and `make dags`: all services were healthy in 94 seconds, the four pipeline DAGs ran green on their own in about 3.5 minutes, gold matched the source row for row, and DataHub showed lineage from the source tables to the marts.

| # | Phase | Delivers | Check |
|---|---|---|---|
| 0 | Scaffold | Git repo, compose files with profiles, `.env.example`, Makefile | `docker compose config` is valid |
| 1 | Storage and catalog | Both Postgres instances, RustFS bucket, Polaris with catalog, principals and roles | An Iceberg table is created and read through the Polaris REST API |
| 2 | Spark | Custom image, master, worker, SQL endpoint | Spark SQL writes a table whose files land in RustFS; a JDBC query returns it |
| 3 | Batch ingestion | Source schema and seed data, batch job, silver merge | Silver row counts match the source; a second run adds nothing; a source update propagates |
| 4 | CDC ingestion | Kafka, Debezium connector, streaming job | An insert, an update and a delete in Postgres each reach silver |
| 5 | Airflow | Custom image, services, ingestion DAGs | Both ingestion DAGs finish green from the UI |
| 6 | dbt | Project, gold and marts models, tests, DAG | `dbt build` passes; the DAG is green |
| 7 | DataHub | Services, recipes, Airflow plugin, ingestion DAG | Datasets and source-to-gold lineage are visible in the UI |
| 8 | Operations | Maintenance DAG, README with runbook | A new team member can go from clone to running pipelines using the README alone |

## 6. Repository layout

```
docker-compose.yml        includes compose/*.yml
compose/                  one file per profile
docker/                   Spark and Airflow image builds (one Dockerfile, shared jar list)
postgres/                 init scripts: metadata databases; source schema, seed, replication setup
polaris/                  catalog, principal and role setup
ingestion/                sources.yml (the table list) and the Debezium connector config
spark/jobs/               batch ingest, CDC stream, silver merge, maintenance
airflow/dags/             ingestion, dbt, DataHub, maintenance
dbt/                      models: staging, gold, marts
datahub/                  ingestion recipes and the lineage script
scripts/                  .env generator and source traffic simulator
```

## 7. Memory

| Group | Estimate (idle / peak) | Measured idle |
|---|---|---|
| Spark (master, worker, SQL endpoint) | 1.2 / 3.5 GB | 1.4 GiB |
| DataHub (backend, frontend, OpenSearch) | 2.4 / 2.4 GB | 2.5 GiB |
| Airflow (API server, scheduler, DAG processor) | 1.2 / 1.4 GB | 1.4 GiB |
| Kafka and Debezium | 1.0 / 1.0 GB | 0.9–1.1 GiB |
| Postgres ×2, RustFS, Polaris | 0.8 / 0.8 GB | 0.6 GiB |
| **Total** | **6.6 / 9.1 GB** | **6.2 GiB** |

Measured peak for the whole stack, while the pipelines ran for the first time on a fresh install: **8.0 GiB**. Docker Desktop is set to 10 GB, which gives containers 9.7 GiB.

After about six hours of running, idle use had grown to **7.5 GiB** as the JVMs filled their heaps. At that level a `docker compose up` on the running stack, which reruns the one-off setup jobs, exhausted memory once: the machine swapped, health checks timed out, and DataHub's setup job was killed. It recovered without data loss. Since then that setup job has a heap cap, the Kafka and Airflow health checks no longer start a JVM or an Airflow process each time, and Docker Desktop was raised to **12 GB** (11.7 GiB for containers).

**Considered and not adopted**

- **One Spark process instead of a cluster.** A single process serving dbt over JDBC and jobs over Spark Connect. Tested on 4.1.4 and it works; it would cut Spark's peak to about 2.0 GB. Not adopted: you chose to keep a real cluster.
- **Debezium Server instead of Kafka Connect.** Saves an estimated 0.2–0.3 GB, but each instance serves one source. Kafka Connect hosts every later connector in the worker already paid for.
- **Merging the two Postgres instances.** Saves about 0.1 GB and removes the isolation between the production source and platform metadata.
- **A DataHub backend heap below 1 GB.** 1 GB is what DataHub's own quickstart sets; I would not go under it without evidence that it stays stable.
- **`airflow standalone`.** It runs the same processes in one container, so it saves nothing.
- **CDC without Kafka (for example Flink CDC).** Kafka stays for DataHub anyway, and Flink costs more than Kafka Connect.

## 8. Decisions taken

Chosen by the project owner:

- **DataHub stays** as the catalog, despite being the largest component.
- **Spark stays a real cluster** (master, worker, and a SQL endpoint) rather than a single process.
- **Kyuubi is the SQL endpoint,** so SQL clients can browse the lakehouse tables.
- **Docker memory is 12 GB**, so the full stack runs together with headroom. It was 10 GB at first, which proved too tight after some hours of running.
- **Ingestion is a hybrid:** batch by default, CDC where the table warrants it.
- **CDC is loaded on a schedule only.** Debezium captures changes continuously; Airflow loads them into the lakehouse every 10 minutes. An always-on streaming mode per table was built and then removed at the owner's request.
- **The source is always active.** A `traffic` service simulates the application with inserts, updates and deletes every 15 seconds, using its own database account.
- **dbt runs through Cosmos,** for per-model visibility in Airflow.

Defaults applied because no other choice was given; each is easy to change:

- **Source data** is a sample e-commerce schema.
- **Method per table:** batch for `customers` and `products`, full reload for `countries`, CDC for `orders`, `order_items` and `payments`.
- **CDC runs every 10 minutes** from Airflow rather than as an always-on stream. The schedule is in `ingestion/sources.yml`.
- **One machine.** Section 9 and the README list what a shared server would need.

Found during the build:

- **Polaris 1.9** no longer creates its database schema; the metadata database init script does.
- **Polaris** must be told to allow `DROP TABLE ... PURGE`; it is off by default.
- **DataHub's Airflow plugin** needs two of Airflow's pinned package versions relaxed. The Dockerfile explains which and why; re-check them on any Airflow or DataHub upgrade.
- **DataHub on Postgres** defaults to a Postgres-backed queue in 1.9. It is switched off so that events use the shared Kafka broker, as designed.
- **The Airflow image is 4.3 GB**, because it carries Spark, a JRE, dbt and the DataHub client.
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
- Authentication on the Spark SQL endpoint and on DataHub's backend API

## 10. v2: a larger shop

Status: **built and verified** (2026-11-27). This section records what was built, what changed from the proposal, and what was measured.

### 10.1 Summary

The platform carries a business now: a source database sized like a medium-sized online retailer, a full dimensional model on top of it, and a DataHub catalog that explains all of it. No service was added.

| | v1 | v2 |
|---|---|---|
| Source tables | 6 | 27 |
| Seed data | 5,000 orders over 90 days, about 23,000 rows | 1,000,000 orders over 12 months, 14.8 million rows |
| Gold models | 4 | 21 (8 dimensions, 13 facts) |
| Marts | 3 | 19 |
| dbt tests | 26 | 169 |
| DataHub | tables, columns, lineage, test results | adds a description on every table and column, relationships between tables, a glossary of 40 terms and 29 metrics, 9 domains, owners, tags, statistics and column-level lineage |

**Decisions taken**

| # | Question | Decision |
|---|---|---|
| 1 | Which tables? | All 27 of section 10.2. |
| 2 | How much history? | A realistic medium-sized retailer: about a million orders over 12 months. |
| 3 | Where do business metrics live? | As glossary terms, each with its formula, linked to the mart column that reports it. DataHub 1.9 has no metric object of its own in the client we use; dbt's semantic layer was not adopted. |
| 4 | One Airflow task per dbt model and per test group? | One task per model, which builds it and runs its own tests; a test that compares two models has a task of its own. The layout first proposed, a task per model and another per test group, was measured: 108 tasks and 22 minutes for a first run, against 68 tasks and 12 minutes. |
| 5 | Invented dashboards in DataHub? | No. |
| 6 | How is gold refreshed at this size? | The six largest facts are incremental: each run recomputes the rows whose inputs changed. Everything else is rebuilt in full. |
| 7 | How long are old table versions kept? | 7 days for bronze and silver, 1 day for gold and marts. |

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

### 10.4 DataHub

Everything is defined in files in the repository and loaded by `catalog_datahub`. Nothing is entered by hand in the DataHub UI.

| In DataHub | Defined in | Loaded by |
|---|---|---|
| Description of every source table and column | `COMMENT` statements in the source schema | the source-database recipe |
| Source primary keys and 45 foreign keys | the schema itself | the same recipe |
| Descriptions on bronze and silver | copied from the source into the tables themselves when they are created, so SQL clients show them too | the lakehouse recipe |
| Descriptions on gold and marts | the dbt `.yml` files | the dbt recipe |
| Glossary: 40 business terms in 8 groups | `datahub/metadata/glossary.yml` | the glossary recipe |
| 29 metrics, each with definition, formula, unit, owner and the mart column that reports it | the same file, in the Metrics group | the same recipe |
| Links from terms and metrics to columns | `meta.glossary_term` on dbt columns; `column_terms` in `datahub/metadata/catalog.yml` for source and silver columns | the dbt recipe; `enrich_catalog.py` |
| 9 domains, 10 teams, 13 people, 7 tags (the company is invented) | `datahub/metadata/catalog.yml` | `enrich_catalog.py organisation` |
| Owner and domain of every table | `meta` in the dbt `.yml` files; `source_tables` in `catalog.yml` | the dbt recipe; `enrich_catalog.py` |
| `pii` on columns with personal data | `pii_columns` in `catalog.yml` | `enrich_catalog.py` |
| 72 relationships between tables | the source's foreign keys (45, on silver); the dbt relationship tests (27, on gold and marts) | `enrich_catalog.py` |
| Column-level lineage from a source column to a mart column | `ingestion/sources.yml` up to silver; dbt's SQL after that | `enrich_catalog.py`; the dbt recipe |
| Row counts, null counts, value ranges | nothing to define | profiling in the lakehouse recipe, read from Iceberg's own statistics |
| Test results | the dbt tests | the dbt recipe |

The five things the proposal listed as unconfirmed were checked against the installed client (1.9.0): the glossary source is included; relationships exist as their own entity; dbt `meta` maps to owners, domains and terms; Iceberg profiling works through Polaris and scans no data; and there is no metric object, so metrics are glossary terms. No image change was needed.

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
| `catalog_datahub`, after each dbt run | about 3 min | |
| `maintain_lakehouse`, nightly | 3.6 min for 94 tables | |

**Memory.** 8.5 GiB idle between runs, and a peak of 10.7 GiB while the pipelines run, of the 11.7 GiB Docker has. Before the worker was limited to one executor the peak was 11.9 GiB. v1 peaked at 8.0 GiB; the difference is the size of the data in the Spark and dbt processes, not new services. By that count there is about 1 GiB of headroom with everything running, and DataHub accounts for 2.5 GiB of the total. That headroom is not enough to run all day: the VM ran out of memory twice on 2026-11-27 (section 10.9). The 10.7 GiB came from sampling `docker stats` during earlier runs, and was not the worst moment.

**Disk.** After the first load of a new install: 3.1 GB for the source database, 0.9 GB for the whole lakehouse, 2.2 GB for Kafka (most of it index files Kafka allocates up front) and 0.2 GB for the rest, 6.3 GB in all. After two hours of running the lakehouse was at 1.5 GB. The images take about 16 GB. The proposal had estimated 15 to 25 GB of data.

### 10.7 Checks

| # | Phase | Result |
|---|---|---|
| 1 | Source schema, comments, seed, access | 27 tables, every table and column commented, 45 foreign keys valid, 22 integrity checks pass at full size |
| 2 | Traffic | 700 rounds on the full database without an error; the integrity checks still pass afterwards |
| 3 | Ingestion | After several cycles with traffic in between, all 27 silver tables match the source row for row; a second run adds nothing; the composite-key table merges correctly; deleted rows are flagged; a merge rewrites 2 or 3 day files |
| 4 | Gold | `dbt build` passes; 20 totals compared between the source and gold or marts agree to the cent, after incremental merges and deletes |
| 5 | Marts | Built from gold; covered by the same comparison |
| 6 | DataHub | Every layer has descriptions, owners, domains and tags; glossary terms are on columns; relationships and column-level lineage are present |
| 7 | Run time, memory and disk | Section 10.6 |
| 8 | Documents | README and this record |

As in v1, the last check was from nothing: every volume deleted, then `make up` and `make dags`. Every table reached silver on the first attempt, all four pipeline DAGs went green within 22 minutes, and the catalog was complete. Two things in that run were not as designed, and neither came from the platform: the machine went to sleep during `make up`, Docker failed one request on waking, and `make up` had to be run a second time; and because the DAGs were unpaused while Kafka Connect was still starting, the first connector check failed and was retried by Airflow two minutes later.

### 10.8 Running it, service by service

v2 adds no service, so the order and the commands are those in the README under "Starting everything again". What differs on a new install:

| Step | On a new v2 install |
|---|---|
| `docker compose up -d --wait postgres-prod` | Generates the shop first, 14.8 million rows, and returns when it is complete: about a minute on its own. Check with `make psql-prod`: `SELECT COUNT(*) FROM orders;` gives about 1,000,000. |
| `docker compose up -d --wait kafka-connect`, then `make connector` | Debezium starts capturing changes. It sends no existing rows. |
| `make dags` | The first load. `ingest_shop_batch` and `ingest_shop_cdc` read every existing row from the source and build bronze and silver; `transform_gold` starts once both have finished; `catalog_datahub` follows it. Check with `make sql`: `SELECT COUNT(*) FROM gold.fct_orders;` |

Every later start is `make up`, and takes about as long as it did in v1.

### 10.9 Found during the build

- **Spark turned one query into a cross join.** In `fct_order_items`, a filter of the form `x IN (subquery)` on a table that the subquery also reads, next to an `OR`, was planned as a join without a condition: 696 million rows, and five minutes instead of twenty seconds. The filter was not needed and was removed; the changed-keys logic is written as plain unions and joins.
- **Iceberg 1.12 no longer accepts the `snapshot-id` read option** for time travel. `SELECT ... VERSION AS OF` is used. The incremental options `start-snapshot-id` and `end-snapshot-id` still work.
- **Iceberg writes partitioned tables with fanout by default**, which is what ran the first silver build out of memory (section 10.5).
- **Docker gives a container 64 MB of shared memory**, which Postgres exhausts on a parallel query over a million rows. `postgres-prod` has 512 MB.
- **`docker compose up --dry-run` never returns** when a service waits on another's health, so it is useful for seeing what a command would start and nothing more.
- **Cosmos passes a dbt model's `meta.owner` to Airflow** as the task owner, so the teams of section 10.4 also show in the Airflow UI.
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
