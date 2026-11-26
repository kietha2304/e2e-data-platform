# E2E Data Platform

An open lakehouse that runs on one machine with Docker Compose. It ingests a Postgres source system by incremental batch and by CDC, builds bronze, silver and gold layers as Iceberg tables, and catalogs everything with lineage.

| Component | Role | Version |
|---|---|---|
| RustFS | Object storage (S3 API) for all lakehouse files | 1.0.6 |
| Apache Polaris | Iceberg REST catalog and access control | 1.9.0 |
| Apache Iceberg | Table format | 1.12.0 |
| Apache Spark | Ingestion, silver builds, and the engine behind SQL queries | 4.1.4 |
| Apache Kyuubi | SQL endpoint (JDBC) for dbt and SQL clients, in front of Spark | 1.12.0 |
| dbt | Gold layer and marts | core 1.12.7, spark 1.11.1 |
| Apache Airflow | Orchestration | 3.4.0 |
| Cosmos | Runs each dbt model and test as an Airflow task | 1.16.0 |
| Kafka and Debezium | Change data capture | 4.2.2 and 3.7.1 |
| DataHub | Catalog and lineage | 1.9.1 |
| PostgreSQL | `postgres-meta` (platform metadata) and `postgres-prod` (the source) | 18 |

## Architecture

```
 postgres-prod ──JDBC, by watermark──────────► Spark batch job ──────┐
 (source OLTP)                                                       ├─► BRONZE ─► Spark merge ─► SILVER ─► dbt ─► GOLD + MARTS
      └──WAL──► Debezium ──► Kafka ──► Spark Structured Streaming ───┘

 Airflow runs every step. DataHub reads the source, Kafka, the catalog and dbt to show lineage.
```

| Layer | Namespace | Built by | Contents |
|---|---|---|---|
| Bronze | `bronze` | Spark | Raw and append-only. Batch tables hold each row version once. CDC tables (`*_cdc`) hold the raw change events. |
| Silver | `silver` | Spark | One row per primary key, typed. Rows deleted at the source are kept with `_is_deleted = true`. |
| Gold | `gold` | dbt | Dimensions and facts. |
| Marts | `marts` | dbt | Datasets shaped for one consumer or question. |

## Requirements

- Docker Desktop with **12 GB of memory** (Settings → Resources). The full stack uses 6 to 7.5 GB when idle and more while pipelines run. It starts with 10 GB, but has no headroom there.
- About 15 GB of disk for images.
- `make`.

## Quick start

```bash
make up      # creates .env with generated secrets, builds images, starts everything
make dags    # unpauses the DAGs; the pipelines then run on their own
make urls    # lists the UIs
```

The first `make up` builds two images and takes several minutes. After that, startup takes about 90 seconds. Within a few minutes of `make dags`, the gold tables are built and DataHub shows lineage from the source tables to the marts.

| UI | Address | Login |
|---|---|---|
| Airflow | http://localhost:8080 | `admin` / `AIRFLOW_ADMIN_PASSWORD` in `.env` |
| DataHub | http://localhost:9002 | `datahub` / `DATAHUB_ADMIN_PASSWORD` in `.env` |
| RustFS console | http://localhost:9001 | `rustfsadmin` / `RUSTFS_SECRET_KEY` in `.env` |
| Spark master | http://localhost:8085 | none |

Query the lakehouse with `make sql`, or connect any JDBC client to `jdbc:hive2://localhost:10000`. The source database is on `localhost:5434` (`make psql-prod`).

The source is never idle: a `traffic` service stands in for the application and writes to it every 15 seconds. It places orders, takes payments, moves orders along, cancels and deletes some, and adds or edits customers and products. `make traffic` shows what it is doing; `make traffic-stop` and `make traffic-start` pause and resume it.

## Monitoring

There is no single dashboard. Each tool shows its own part:

| To see | Go to |
|---|---|
| Pipeline runs, task logs, retries | Airflow, http://localhost:8080 |
| Tables, columns, lineage, dbt test results | DataHub, http://localhost:9002 |
| Spark jobs and SQL queries | Spark master, http://localhost:8085. Queries from dbt and SQL clients: http://localhost:4040, available while the SQL endpoint's Spark application is running |
| Files in the lakehouse | RustFS console, http://localhost:9001 |
| Service health and memory | `make ps`, `make mem`, `make logs s=<service>` |
| CDC: connector state, how far Debezium is behind, topic sizes | `make cdc-status` |
| Kafka topics, and the messages on one | `make kafka-topics`, `make kafka-tail TOPIC=shop.public.orders` |
| Logins | `make passwords` |

Tools on your machine can reach Kafka at `localhost:29092`.

### Querying with DBeaver or another SQL client

Create an **Apache Spark** (or Apache Hive) connection: host `localhost`, port `10000`, any username, empty password. The URL is `jdbc:hive2://localhost:10000`.

The client's tree shows the schemas `bronze`, `silver`, `gold` and `marts` with every table and its columns.

```sql
select * from gold.fct_orders limit 20;
select * from marts.daily_sales order by order_date desc limit 10;
select op, count(*) from bronze.shop_orders_cdc group by op;
```

The endpoint is Apache Kyuubi, which runs the queries on the Spark cluster. It starts its Spark application on the first connection and stops it after 30 minutes without one, so the first query after a quiet spell takes about 15 seconds longer.

## Pipelines

| DAG | Runs | What it does |
|---|---|---|
| `ingest_shop_batch` | Hourly | Batch tables: source → bronze → silver |
| `ingest_shop_cdc` | Every 10 minutes | Checks the Debezium connector, then CDC tables: Kafka → bronze → silver |
| `transform_gold` | After both ingestion DAGs have refreshed silver (hourly in practice) | dbt models and tests for gold and marts. Cosmos renders each model and each test group as its own task, so one can fail, be read and be retried on its own |
| `catalog_datahub` | After `transform_gold` | Loads metadata and lineage into DataHub |
| `maintain_lakehouse` | Nightly, 02:00 UTC | Compacts small files, expires snapshots older than 7 days, removes unreferenced files |

All Spark and dbt tasks share an Airflow pool with one slot, so heavy work never overlaps.

Tables refresh at different speeds, so gold can briefly hold an order whose customer or product has not arrived yet (orders come by CDC, new customers and products with the hourly batch). The two dbt checks that compare facts with dimensions therefore warn instead of failing; the gap closes on the next batch load.

## Ingestion

[ingestion/sources.yml](ingestion/sources.yml) lists every ingested table and its method. Both methods, the silver build, the Debezium connector and the DAGs read this file.

| | Batch (default) | CDC |
|---|---|---|
| How | Reads rows changed since the last run, by `watermark_column` | Reads the database's change log through Debezium |
| Freshness | The DAG schedule (hourly) | The DAG schedule (10 minutes) |
| Hard deletes | Seen only for tables without a watermark, which are reloaded in full | Captured |
| Use it for | Most tables | Large tables that change often, tables where deletes matter, tables with no reliable `updated_at` |

### Add a batch table

Add it to `sources.yml`. The next run of `ingest_shop_batch` loads it.

```yaml
      suppliers:
        primary_key: [supplier_id]
        watermark_column: updated_at   # leave out to reload the table in full each run
```

### Add a CDC table

1. In the source database: `ALTER PUBLICATION edp_cdc ADD TABLE <table>;`
2. Add the table to `sources.yml` with `method: cdc`.
3. Run `make connector`, or wait for the next `ingest_shop_cdc` run. Changes are captured from this point.
4. Run `make cdc-snapshot TABLE=<table>` once to load the rows that already existed.

Column types for CDC tables are read from the source table, so there is nothing else to declare.

### Add a gold model

Add a `.sql` file under [dbt/models/gold](dbt/models/gold) or [dbt/models/marts](dbt/models/marts), with tests and descriptions in the folder's `.yml` file. A new source table also needs an entry in [dbt/models/staging/shop/_shop__sources.yml](dbt/models/staging/shop/_shop__sources.yml). Try it with `make run-dbt`. The model appears as new tasks in `transform_gold` within a minute or two; nothing in the DAG needs editing.

### Run a step by hand

`make run-batch`, `make run-cdc`, `make run-silver`, `make run-dbt` and `make run-maintenance` run the same code the DAGs run. Every ingestion step is safe to repeat: a second run adds nothing.

## Operations

**Memory.** `make mem` shows use per container. `COMPOSE_PROFILES` in `.env` selects the optional groups: `airflow`, `cdc`, `datahub`, `traffic`. DataHub is the largest at about 2.5 GB. To run without it, remove `datahub` from `COMPOSE_PROFILES` and set `DATAHUB_LINEAGE_ENABLED=false`.

Idle use grows from about 6 GB after startup to about 7.5 GB after some hours, as the Java services fill their heaps; a running pipeline adds about 2 GB. `make up` also reruns the one-off setup jobs on top of whatever is already running. With only 10 GB for Docker this once pushed the machine into swapping, which shows up as services turning unhealthy for no clear reason. If you see that, check Docker's memory setting first, or run without DataHub.

**After the laptop sleeps.** Airflow does not replay every run it missed; the next run catches up, because each ingestion step continues from where it stopped. A run that starts in the first minute after waking can fail on expired storage credentials; it is retried automatically.

**Stopping.** `make down` stops everything and keeps all data. `make clean` deletes every volume after asking for confirmation.

**Retention.** Snapshots older than 7 days are expired nightly, so time travel reaches back 7 days. Change this in [airflow/dags/maintenance.py](airflow/dags/maintenance.py) by passing `--snapshot-retention-days`.

**Rebuilding silver.** Silver can always be rebuilt from bronze: `make run-silver ARGS=--full-refresh`.

**Upgrading.** Image versions are in `.env`. Library versions (Iceberg jars, dbt, the DataHub client) are in [docker/Dockerfile](docker/Dockerfile); run `make build` after changing them. Spark is held at 4.1 because Iceberg 1.12 publishes no runtime for a newer Spark.

**Lineage looks incomplete in DataHub.** DataHub caches impact-analysis results for 5 minutes. The lineage graph on each dataset's page is always current.

## Security

This setup is for one machine. Before putting it on a shared server, note what is missing:

- Every port is bound to `127.0.0.1`. `HOST_BIND` in `.env` controls this.
- There is no TLS between services.
- The Spark SQL endpoint has no authentication, and DataHub's backend API accepts calls without a token.
- Secrets are in `.env` and are passed to containers as environment variables.
- Polaris uses the RustFS admin keys to issue short-lived credentials. Spark, dbt and DataHub never hold storage keys; they authenticate to Polaris with their own accounts (`svc_engine` read-write, `svc_reader` read-only).
- There are no backups.

## Repository layout

```
docker-compose.yml    includes compose/*.yml
compose/              services, one file per group
docker/               Spark and Airflow images
postgres/             init scripts for both databases
polaris/              catalog, roles and service accounts
ingestion/            sources.yml and the Debezium connector config
spark/jobs/           batch ingest, CDC ingest, silver build, maintenance
spark/conf/           Spark settings shared by the cluster and Airflow
airflow/dags/         the five DAGs
dbt/                  staging, gold and marts models
datahub/              ingestion recipes and the lineage script
scripts/              .env generator and traffic simulator
PLAN.md               the design, the decisions behind it and measured memory
```
