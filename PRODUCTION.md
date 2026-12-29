# Taking the platform to production

[README.md](README.md) describes the platform as it runs on one laptop. This document says what has to change before real sellers and a real marketplace depend on it: what carries over as it is, what each component becomes, the order to do it in, and the checks before going live.

**Status: a guide, not a build.** Nothing in this document is built or tested. The numbers it uses come from the laptop (see README, [How fast it is](README.md#how-fast-it-is) and [Pipelines](README.md#pipelines)); in production they are a starting point for sizing, not a promise.

**Contents:** [What production has to deliver](#what-production-has-to-deliver) · [What carries over, and what does not](#what-carries-over-and-what-does-not) · [Target architecture](#target-architecture) · [Component by component](#component-by-component) · [Security and privacy](#security-and-privacy) · [Data quality and observability](#data-quality-and-observability) · [Reliability](#reliability) · [Environments and delivery](#environments-and-delivery) · [Sizing](#sizing) · [Order of work](#order-of-work) · [Go-live checklist](#go-live-checklist) · [Decisions to take first](#decisions-to-take-first)

## What production has to deliver

The platform serves two kinds of reader, and they need different things. Agree on the targets for each before building, because they decide most of what follows. The figures below are suggested starting points.

| | Internal analytics | Merchant dashboard |
|---|---|---|
| Who | The marketplace's own teams, analysts, dbt | Every seller, in their seller centre |
| How many at once | Tens | Hundreds to thousands of open dashboards, a share of them asking at the same moment |
| Freshness | CDC tables within 15 minutes of the source, everything else within the hour | The hourly build of the serving tables |
| Response time | Seconds to minutes per query | 95% of questions under 300 ms, 99% under 1 s, at the expected peak (double-day sales, 11.11) |
| Availability | Business hours; a failed run may be rerun the next hour | Every day, all day; the dashboard may show data an hour old, but must not be down |
| Isolation | Per team, by table, column and row (Ranger) | A seller sees their own shop and nothing else, ever |

Three things follow directly from these targets:

- **The dashboard must not share CPUs with Spark.** On the laptop, the serving engine of the time (StarRocks) answered about a tenth as many dashboard questions a second while ingestion and dbt ran as when Spark was idle. In production the serving engine and the batch engine run on separate machines.
- **The seller comes from the login, not from the address.** Today the API takes the shop from the URL (`/api/shops/{shop_id}/...`) and anyone can open any shop. In production the shop must come from the seller's authenticated session.
- **A failure in the hourly pipeline must not take the dashboard down.** Serving tables are replaced whole by each dbt run. If a run fails, the previous tables stay in place, and the dashboard shows older data, with `refreshed_at` in `shop_overview` saying how old.

## What carries over, and what does not

**Carries over as it is.** These are the design, and production keeps them:

- **One copy of every table**, in Iceberg, with **one catalog**, Polaris, that both engines go through. No engine keeps its own copy.
- **Short-lived storage credentials** handed out by Polaris per table. No engine holds a storage key.
- **The layers** (bronze, silver, gold, marts, serving), the per-table choice of batch or CDC in [ingestion/sources.yml](ingestion/sources.yml), and the silver build that reads only what bronze gained since its last run.
- **The dbt project**: its models, descriptions, tests and layout (month partitions, rows sorted by market and shop).
- **The serving contract**: tables shaped for one question each, sorted by shop or user. Every table is about one shop or one buyer and carries its `shop_id` or `user_id`; `shop_overview` says what "today" is per market.
- **The API's discipline**: a fixed set of questions, every parameter checked and bound, one statement on one table per question.
- **The CDC heartbeat** that keeps the replication slot moving, and the rule that a replication slot is watched.

**Laptop compromises that must go:**

| On the laptop | Why it is there | In production |
|---|---|---|
| Everything on one machine in Docker Compose | It fits in 12 GB | Separate machines per role, on Kubernetes or managed services |
| One Spark executor and one Airflow pool for all heavy work: one gold build, five nightly marts or one Spark job at a time | Memory | Executors that scale with the work, and separate pools per workload |
| A generated source database and a simulator | There is no real marketplace | The marketplace's own database, read through a replica for batch and the primary's log for CDC |
| One broker, one of everything, no replicas | Memory | At least three of each stateful service, across zones |
| Secrets in `.env`, passed as environment variables | Simplicity | A secrets manager, injected at run time, rotated |
| No TLS, no authentication on the SQL endpoint, no login on the dashboard | Simplicity | TLS everywhere, Kyuubi authentication, the marketplace's own login for sellers |
| RustFS's admin keys used by Polaris to issue credentials | RustFS has no role service | Cloud object storage and a role that Polaris assumes, scoped per table |
| No backups, no alerts | One user, who watches | Backups with tested restores, alerts that reach someone |
| Gold, marts and serving built every two hours, and only when silver has changed | Halves the work on a machine that does other things too | Every hour: `GOLD_EVERY` in [airflow/dags/gold_refresh.py](airflow/dags/gold_refresh.py) |

## Target architecture

```
                         marketplace application
                                  │
                ┌─────────────────┴──────────────────┐
                ▼                                    ▼
      ┌──────────────────┐                ┌──────────────────┐
      │ Postgres primary │ ── replication ►│ Postgres replica │
      └────────┬─────────┘                └────────┬─────────┘
               │ change log (logical slot)         │ batch reads (JDBC)
               ▼                                   │
      ┌──────────────────┐   ┌───────────────┐     │
      │ Debezium on      │──►│ Kafka         │     │
      │ Kafka Connect ×2 │   │ 3 brokers     │     │
      └──────────────────┘   └───────┬───────┘     │
                                     ▼             ▼
 ┌─ BATCH ENGINE (its own nodes) ───────────────────────────────────────────────┐
 │  Spark on Kubernetes: ingestion, silver, maintenance, dbt                    │
 │  Kyuubi ×2 (authenticated, Ranger plugin): SQL for the marketplace's people  │
 │  Airflow: scheduler ×2, workers, managed Postgres                            │
 └──────────────────────────────────────┬───────────────────────────────────────┘
                                        │ reads and writes tables
                                        ▼
 ┌─ LAKEHOUSE ──────────────────────────────────────────────────────────────────┐
 │  Polaris ×2 on managed Postgres: catalog, access, short-lived credentials    │
 │  Object storage (S3 or equivalent): bucket per environment, encrypted        │
 └──────────────────────────────────────┬───────────────────────────────────────┘
                                        │ reads gold, marts, serving
                                        ▼
 ┌─ SERVING (its own nodes) ────────────────────────────────────────────────────┐
 │  ClickHouse ×N, scaling with load, each with a local SSD cache               │
 │  Insights API ×N behind a load balancer, seller identity from the login      │
 └──────────────────────────────────────┬───────────────────────────────────────┘
                                        ▼
                         seller centre (browser, mobile app)

 Alongside: secrets manager · metrics, logs and alerts · Ranger
```

## Component by component

### Source database and change capture

- **Batch reads go to a replica.** The batch job reads every changed row each hour, and the first load reads every table in parallel key ranges; neither belongs on the primary. Point `MARKETPLACE_JDBC_URL` at a read replica. Watermarks on `updated_at` need the column to be set on every update; the source schema relies on triggers for this, and the real application's tables must be checked for it table by table.
- **CDC reads the primary's log.** The replication slot is created on the primary. Postgres 16 can also decode on a standby, and Postgres 17 can keep a slot in step on a standby so that it survives a failover (`failover = true` with `sync_replication_slots`); without that, a failover loses the slot and CDC needs a new snapshot. Agree with the database's owners on: the publication (`edp_cdc`), the replication user, `max_slot_wal_keep_size` (the laptop uses 4 GB; size it to a few hours of the primary's peak log), and what happens to the slot at a failover.
- **Watch the slot.** The laptop lost its slot once, when a large load wrote more log than the idle slot could hold back. The heartbeat row now prevents that, but alert on `pg_replication_slots.wal_status` leaving `reserved` and on the lag in bytes, and keep the recovery runbook from the README ([CDC stopped](README.md#operations)) where the on-call engineer will find it.
- **Kafka.** Three brokers (KRaft), replication factor 3, `min.insync.replicas=2`, topic retention long enough to replay a weekend of changes. Run Kafka Connect as two workers in distributed mode. The events are JSON without a schema registry today; a registry with Avro or Protobuf catches a column change in the source before it breaks the silver build.
- **Initial load at go-live.** The CDC job reads a table's existing rows straight from the source the first time; on a production database, run that against the replica and outside peak hours.

### Storage and catalog

- **Object storage.** Cloud object storage (S3, GCS, Azure, or an on-premises S3 service with erasure coding and replication). One bucket per environment, encrypted with a managed key, public access blocked. Do not turn on object versioning for the lakehouse bucket: Iceberg already keeps snapshots, and versioning would keep every expired file as well. Lifecycle rules should only clean up incomplete multipart uploads; deleting files is `maintain_lakehouse`'s job.
- **Polaris.** At least two instances behind a load balancer, on a managed Postgres with backups. Configure the catalog's storage with a role that Polaris assumes to issue credentials scoped to one table's location, instead of the admin keys used on the laptop. Keep the service accounts (`svc_engine` read and write, `svc_reader` and `svc_serving` read only) and add one per new consumer; rotate their secrets (the laptop sets `credentialRotationRequired: false`).

### Batch engine

- **Spark on Kubernetes** (the Spark operator) or a managed Spark service. Remove the laptop's limits: `SPARK_WORKER_MEMORY` sized for one executor, `spark.dynamicAllocation.maxExecutors=1`, and the Airflow pool that makes ingestion and dbt wait for each other. Give ingestion, dbt and maintenance their own pools so that a long maintenance run cannot hold up the hourly build.
- **Kyuubi.** Two or more servers with high availability through ZooKeeper or etcd. Turn on authentication (LDAP or the company's identity provider) and use user or group share levels, so that each team's queries run in an engine with its own identity. That identity is what the Ranger plugin checks ([PLAN.md](PLAN.md), section 11). dbt keeps a service user with its own engine.
- **The SQL endpoint's driver.** On the laptop the driver's memory grew over hundreds of queries until it was restarted. Watch driver memory per engine and let engines expire after a number of hours or queries.

### Transformation

- **Extend the incremental tables as the data grows.** The 16 tables that were slowest to build replace only the months that can have changed ([dbt/macros/incremental.sql](dbt/macros/incremental.sql)); everything else is rebuilt in full. Watch the build time per model, and convert the next one when rebuilding it takes much longer than dbt needs to start. Compare each with a full rebuild, row by row, before relying on it. Keep ingestion from changing silver while dbt reads it, as the shared pool does here, or widen the three minutes of overlap those macros allow for.
- **Keep serving tables atomic.** A serving table is replaced in one commit by dbt, so a reader sees the old table or the new one, never half of each. Keep it that way: do not switch serving models to incremental merges without checking that the dashboard can tolerate a table caught between two runs.
- **dbt in CI.** Every change to a model runs `dbt build` on the changed models and everything downstream (`state:modified+`) against a staging environment with the generated marketplace at 5% (`SEED_SCALE=0.05`, about 2 million rows, minutes to load). A failing test blocks the merge.
- **Protect the serving contract.** A serving table's columns are the API's input. Keep the check that compares each model's columns with its YAML, and add one that compares the serving YAML with the statements in [apps/insights/app/queries.py](apps/insights/app/queries.py), or use dbt's enforced model contracts if the adapter version in use supports them.

### Orchestration

- **Airflow** on Kubernetes (the official Helm chart) or a managed service: two schedulers, the Kubernetes or Celery executor so that tasks no longer run inside the scheduler, a managed Postgres for its metadata, DAGs shipped in the image or by git-sync.
- **Alerts.** A failed task, a DAG run longer than its usual time by a margin, and a serving build that has not finished for two hours each page someone. The README's expected warnings (relationship tests between CDC facts and batch dimensions) should not.
- **Schedules.** `transform_marts_daily` runs at 20:00 UTC, after midnight in all six markets. Keep that rule if markets are added in other time zones.

### Serving engine

- **Several ClickHouse servers**, on their own machines, behind a load balancer. They hold no data, so each one can answer any question alone, and servers can be added for a sale day and removed afterwards. Give each a local SSD and turn on ClickHouse's filesystem cache, so that repeated questions about busy shops are answered without a trip to object storage. Each server needs the same databases, users and views: run `clickhouse/setup.sh` and the text-to-sql agent's dbt project against every one, or keep users and views in ClickHouse Keeper.
- **Keep internal queries off the dashboard's capacity.** If analysts or the text-to-sql agent also query ClickHouse, give them servers of their own, or limit them with a workload and a settings profile of their own.
- **Keep the laptop's two settings**: background statistics collection off, because every hourly rebuild would trigger new collection, and the per-query metrics report to Polaris off (`iceberg.catalog.rest-metrics-reporting-enabled = false`), which cost a third of the throughput on the laptop.
- **Measure before sizing.** `make loadtest` runs the dashboard's real questions with weighted shops and reports throughput and percentiles. Run it against staging at full size, with the pipelines running, and size compute nodes from that, with room for a double-day peak.

### Insights API and dashboard

- **Identity.** The seller logs in to the marketplace, not to this app. The API receives the marketplace's session or a token it can verify, and takes the shop from it, and from `shop_staff` the person's role in that shop. The shop id disappears from the URL, or is accepted only when it matches the token. This is the one change without which the dashboard must not go live.
- **Roles.** `shop_staff.role` says what a person may see: an owner or manager sees the wallet, customer service perhaps only operations and ratings. Decide the matrix with the seller-centre team and enforce it in the API.
- **Caching.** The serving tables change once an hour. A short cache per shop, question and period (60 seconds, keyed also by `shop_overview.refreshed_at`) absorbs a seller pressing reload and a busy shop opened by several staff at once.
- **Scale and protect.** Several API instances behind a load balancer, a rate limit per seller, the static files from a CDN, request and error metrics per question. The API already reports how long each question spent in the engine (`Server-Timing`); keep it in the logs.
- **Buyer endpoints.** The three buyer endpoints exist and are untested in a browser; they need the same identity rule (the buyer from the login) before anyone outside the team can reach them.

### Access control

- **Ranger**: the design is in [PLAN.md](PLAN.md), section 11 (Kyuubi's Spark plugin, rules in one file in the repository, users and groups from the company directory). Its rule set must be rewritten for the marketplace's tables before it is built.

## Security and privacy

- **Network.** Only the API and the seller-centre front end face the internet. Everything else is reachable only inside the platform's network, with network policies between services. TLS on every connection, including to Postgres, Kafka, Polaris, Kyuubi and ClickHouse.
- **Secrets** live in a secrets manager and are injected at run time. Nothing in images or in the repository. Rotate the Polaris service accounts, the database users and the ClickHouse users on a schedule.
- **Least privilege** is already the pattern and should stay so: batch ingestion reads with a read-only user, CDC with a replication user, ClickHouse through a catalog account limited to three namespaces, with a user per application that can only read its own part.
- **Personal data.** Users' email, name and phone, and delivery addresses, are personal data and are described as such in the source schema. They are copied to bronze and silver, and to `dim_users` and `dim_buyers` in gold. The serving tables hold none. Before go-live:
  - mask or restrict those columns for everyone who does not need them (Ranger);
  - write down what happens on a deletion request under each market's data protection law (for example Indonesia's PDP Law, Thailand's PDPA, Singapore's and Malaysia's PDPA, the Philippines' Data Privacy Act, and Vietnam's personal data protection rules): the row has to go from silver and gold, from bronze, whose CDC tables hold every past version of it, and from Kafka's retained topics, and the old snapshots and files that still hold it must expire;
  - decide where the data may be stored, since some of these laws restrict moving personal data out of the country.
- **Audit.** Keep who queried what (Kyuubi's and ClickHouse's query logs, Ranger's audit once built) for as long as the company's policy requires.

## Data quality and observability

- **Tests**: a model's own tests run with every build of it, and fail the task. The 27 relationship tests between CDC facts and batch dimensions warn by design and run once a night.
- **Freshness**: alert when `serving.shop_overview.refreshed_at` is more than two hours old, when the newest `ordered_at` in silver is more than 30 minutes behind the source, and when the CDC lag in Kafka grows run after run.
- **Reconciliation**: `marts.finance_settlement_reconciliation` already checks settlements against completed orders and wallet income. Add a daily count of orders, payments and settlements in the source against silver and gold for the previous day, by market, as the README's 5% check did by hand.
- **Generated-data checks**: [postgres/prod/checks.sql](postgres/prod/checks.sql) checks the generated marketplace. Most of its rules (order totals, the escrow formula, ledgers that add up) hold for the real one too; run them against the replica as a nightly control, and investigate any that fail rather than expecting none.
- **Metrics and logs** for each component in one place: Postgres slot state and lag, Kafka and Connect lag, Spark job and executor memory, Airflow run durations, Polaris request errors, ClickHouse query latency and queries running at once, the API's latency per question and error rate. Logs centralised and searchable by run and request.
- **Memory.** On the laptop, two kernel out-of-memory kills were found only by reading the kernel log. In production every service has memory requests and limits that sum to what its node has, and a killed container raises an alert.

## Reliability

| What | Backed up how | Restored how |
|---|---|---|
| Polaris's catalog (`polaris` database) | Managed Postgres backups with point-in-time recovery | Restore the database; the tables' files are untouched |
| Airflow's metadata | The same | Restore, or recreate: DAG history is useful, not essential |
| The lakehouse files | Replicate the bucket to a second region or site. Iceberg snapshots are not backups: they live in the same bucket | Point Polaris at the replica |
| Kafka | Not backed up. Its retention is the buffer | Replay from the source with a CDC snapshot (`make cdc-snapshot`) if the topics are lost |
| ClickHouse | Nothing of the lakehouse to back up. If the text-to-sql agent's traces matter, back up the database `langfuse`. Its users and catalog are recreated by `clickhouse-setup`, its views by the text-to-sql agent's dbt project | Redeploy |
| Silver, gold, marts, serving | Rebuildable from bronze and silver | `build_silver.py --full-refresh`, `dbt build --full-refresh` |

Agree on how much data may be lost (RPO) and how long the dashboard may be down (RTO), then rehearse a restore of the catalog and a full rebuild from bronze in staging before go-live, and once a quarter after.

Keep runbooks for: CDC slot lost, a failed serving build, ClickHouse unavailable (the API answers 503 and the seller centre shows a notice), a bad dbt change in production (roll back the image; the previous serving tables are one Iceberg snapshot back for a day).

## Environments and delivery

| Environment | Runs on | Data | For |
|---|---|---|---|
| Development | A laptop, with this repository's Docker Compose | Generated, `SEED_SCALE=0.05` | Writing and trying changes |
| Staging | The production setup, smaller | Generated at full size, or a masked copy of production | CI, load tests, restore rehearsals |
| Production | The target architecture | The marketplace's own | Sellers and the marketplace's teams |

- **Infrastructure as code** for every environment (Terraform or the cloud's equivalent), and Helm charts or manifests for the services, versioned with this repository.
- **CI on every change**: Python and shell checks, `dbt parse`, the column comparison between models and their YAML, the API's own tests (there are none yet; write them for the period logic and the identity rule first), building the images, scanning them.
- **CD**: deploy to staging on merge, to production on approval, with the same images.
- **What not to deploy**: the seed and `checks.sql` belong to development and staging; the stand-in tables (`apps/insights/dev`) and the load test do not belong in production images.

## Sizing

Sizes depend on the real marketplace's volume and on the targets agreed above, so this is only how to start:

- **Spark**: the first full load took about 50 minutes on one 1 GB executor and the first full dbt build 36 minutes. With executors that scale, the hourly run should be bounded by the incremental facts, not by the machine. Measure in staging at production volume.
- **ClickHouse**: on the laptop, held to two cores, it answered about 115 dashboard questions a second at 10 sellers asking at once, with a median of 88 ms and a 95th percentile of 160 ms. Each dashboard opening asks nine questions. Start staging with three servers of 8 cores and 32 GB with local SSD, load-test at the expected peak, and add servers until the 95th percentile meets the target with room to spare.
- **Postgres replica, Kafka, Polaris**: small next to the above; size them for availability first.
- **Storage**: not measured for the marketplace. For the earlier shop, a 15-million-row source made a lakehouse of 0.9 GB after the first load and 1.5 GB two hours later. Growth comes from bronze, which is append-only, and from snapshots until they expire.

## Order of work

| # | Step | Done when |
|---|---|---|
| 1 | Decide the targets, the cloud or site, and the managed services ([Decisions to take first](#decisions-to-take-first)) | Written down and agreed |
| 2 | Environments, infrastructure as code, secrets manager, networks | Staging can be created and destroyed from the repository |
| 3 | Object storage, Polaris with an assumed role, its Postgres | Spark in staging reads and writes through Polaris with scoped credentials |
| 4 | Spark on Kubernetes, Kyuubi with authentication, Airflow | The current pipelines run unchanged in staging on the generated data at full size |
| 5 | Gold every hour (`GOLD_EVERY`), with the incremental tables at production volume | The hourly `transform_gold` stays under 15 minutes at full size |
| 6 | ClickHouse servers, the API with identity from the login, caching | The load test meets the dashboard's targets in staging with the pipelines running |
| 7 | Metrics, logs, alerts, runbooks | Every alert in this document fires in a staging drill |
| 8 | Ingestion from the real database: replica, publication, slot, initial load | Silver matches the source for every table, by count and by checksum on a sample |
| 9 | Ranger, personal-data handling | Rules in place, a deletion request rehearsed end to end |
| 10 | Restore rehearsal, game day at peak load | [Go-live checklist](#go-live-checklist) complete |

## Go-live checklist

- [ ] A seller can see only their own shop, and a member of staff only what their role allows, checked by trying to open another shop's id.
- [ ] Every connection uses TLS; no secret is in an image, the repository or an environment file.
- [ ] The dashboard meets its response time at the expected peak in staging, with the pipelines running.
- [ ] A failed `transform_gold` leaves the dashboard working on the previous tables, and raises an alert.
- [ ] The replication slot's state and lag are alerted on; the CDC runbook has been followed once in staging.
- [ ] Silver matches the source for every table on the first day.
- [ ] A restore of the catalog and a rebuild from bronze have been rehearsed, with times recorded.
- [ ] Personal-data columns are restricted, and the deletion procedure is written and rehearsed.
- [ ] On-call knows the runbooks, and every alert reaches a person.

## Decisions to take first

| Question | Options | Suggestion |
|---|---|---|
| Where it runs | A cloud provider, or the company's own data centres | Wherever the marketplace's database already is: CDC and batch reads should not cross a wide network |
| Kubernetes or managed services | Run Spark, Kafka, Airflow and ClickHouse on Kubernetes; or use managed Kafka, managed Airflow, managed Spark and managed ClickHouse | Managed where the team is small. The design depends on Iceberg and Polaris, not on who runs the engines |
| Catalog | Polaris as here, or a managed Iceberg REST catalog | Polaris, unless a managed catalog vends scoped credentials and both engines support it |
| Serving engine | ClickHouse as here | Keep it: it reads Polaris directly with vended credentials, and the API, the views and the metrics of the text-to-sql agent are built around it |
| How sellers log in | The marketplace's existing session, or a token issued to this app | The existing session, verified by the API; one login for the seller centre |
| Targets | The figures in [What production has to deliver](#what-production-has-to-deliver) | Agree them with the seller-centre team before sizing anything |
