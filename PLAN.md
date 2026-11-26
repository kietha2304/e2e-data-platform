# E2E Data Platform — Design and Build Record

Status: **built and verified** (2026-11-24). To run the platform, see [README.md](README.md). This document records the design, the decisions behind it, and what was measured.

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
