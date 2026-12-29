# Day-to-day commands for the platform. Run `make` to list them.

SHELL := /bin/bash
COMPOSE := docker compose
# Jobs run by hand use the Kyuubi container, which has spark-submit, the job
# code and the same environment Airflow gives its tasks.
SPARK_EXEC := docker exec edp-kyuubi-1
SUBMIT := $(SPARK_EXEC) spark-submit --driver-memory 512m --conf spark.driver.host=kyuubi --conf spark.ui.enabled=false
JOBS := /opt/platform/spark/jobs
SOURCE ?= marketplace
# Every optional group, so that down and clean also reach the ones switched off in .env.
ALL_PROFILES := --profile airflow --profile cdc --profile traffic --profile clickhouse --profile spark --profile source
SCHEMA ?= public
N ?= 5

.DEFAULT_GOAL := help
.PHONY: help init build up up-dashboard down restart ps logs mem urls passwords clean \
        kafka-topics kafka-tail cdc-status \
        sql psql-prod traffic traffic-stop traffic-start \
        run-batch run-cdc run-silver run-dbt run-maintenance connector cdc-snapshot dags dags-pause

help: ## List the commands
	@grep -E '^[a-zA-Z_-]+:.*## ' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

# ----------------------------------------------------------------- lifecycle

init: ## Check that .env exists
	@./scripts/init-env.sh

build: init ## Build the Spark, Kyuubi and Airflow images
	$(COMPOSE) build

up: init ## Start everything selected by COMPOSE_PROFILES in .env
	$(COMPOSE) up -d
	@$(MAKE) --no-print-directory urls

up-dashboard: init ## Start only the merchant dashboard and what it reads; run make down first if the pipelines are up
	COMPOSE_PROFILES=clickhouse $(COMPOSE) up -d
	@set -a; . ./.env; set +a; echo "  Insights         http://localhost:$$INSIGHTS_PORT"

down: ## Stop everything, keeping all data
	$(COMPOSE) $(ALL_PROFILES) down

restart: down up ## Stop and start

ps: ## Show service status
	@$(COMPOSE) ps --format 'table {{.Service}}\t{{.Status}}'

logs: ## Follow logs, e.g. make logs s=airflow-scheduler
	$(COMPOSE) logs -f --tail 100 $(s)

mem: ## Show memory use per container
	@docker stats --no-stream --format 'table {{.Name}}\t{{.MemUsage}}\t{{.CPUPerc}}' | (read -r header; echo "$$header"; sort)

urls: ## Print the UIs and where to find their logins
	@set -a; . ./.env; set +a; \
	echo ""; \
	echo "  Airflow          http://localhost:$$AIRFLOW_PORT           user: $$AIRFLOW_ADMIN_USER   password: AIRFLOW_ADMIN_PASSWORD in .env"; \
	echo "  RustFS console   http://localhost:$$RUSTFS_CONSOLE_PORT           user: $$RUSTFS_ACCESS_KEY  password: RUSTFS_SECRET_KEY in .env"; \
	echo "  Spark master     http://localhost:$$SPARK_MASTER_UI_PORT"; \
	echo "  SQL (JDBC)       jdbc:hive2://localhost:$$SQL_PORT   or: make sql"; \
	echo "  Insights         http://localhost:$$INSIGHTS_PORT           leads to /internal, /seller and /buyer; there is no login"; \
	echo "  ClickHouse       http://localhost:$${CLICKHOUSE_HTTP_PORT:-8123}           for SQL clients, or: make serve-sql"; \
	echo "  Source Postgres  localhost:$$PROD_PG_PORT                    or: make psql-prod"; \
	echo ""

passwords: ## Print the generated logins for the UIs and databases
	@set -a; . ./.env; set +a; \
	echo ""; \
	echo "  Airflow            $$AIRFLOW_ADMIN_USER / $$AIRFLOW_ADMIN_PASSWORD"; \
	echo "  RustFS console     $$RUSTFS_ACCESS_KEY / $$RUSTFS_SECRET_KEY"; \
	echo "  ClickHouse         $${CLICKHOUSE_EXTERNAL_USER:-insights_external} / $$CLICKHOUSE_EXTERNAL_PASSWORD   (reads serving; administrator: $${CLICKHOUSE_ADMIN_USER:-admin} / $$CLICKHOUSE_ADMIN_PASSWORD)"; \
	echo "                     $${CLICKHOUSE_INTERNAL_USER:-insights_internal} / $$CLICKHOUSE_INTERNAL_PASSWORD   (reads gold, marts and internal_mcp)"; \
	echo "                     $${CLICKHOUSE_MCP_READER_USER:-internal_mcp_reader} / $$CLICKHOUSE_MCP_READER_PASSWORD   (reads internal_mcp; for the MCP server)"; \
	echo "                     $${CLICKHOUSE_MCP_WRITER_USER:-internal_mcp_writer} / $$CLICKHOUSE_MCP_WRITER_PASSWORD   (writes the views in internal_mcp; for its dbt project)"; \
	echo "  Source Postgres    $$PROD_PG_USER / $$PROD_PG_PASSWORD   (localhost:$$PROD_PG_PORT, database $$PROD_PG_DB)"; \
	echo "  Metadata Postgres  $$META_PG_USER / $$META_PG_PASSWORD   (localhost:$$META_PG_PORT)"; \
	echo ""

clean: ## Stop everything and DELETE all data (asks first)
	@read -r -p "This deletes every volume: source data, lakehouse, metadata. Type 'delete' to continue: " answer; \
	if [ "$$answer" = "delete" ]; then $(COMPOSE) $(ALL_PROFILES) down -v; else echo "Cancelled."; fi

# ------------------------------------------------------------------- explore

sql: ## Open a SQL prompt on the lakehouse
	docker exec -it edp-kyuubi-1 kyuubi-beeline -u jdbc:hive2://kyuubi:10009 -n $$USER --silent=true

serve-sql: ## Open a SQL prompt on ClickHouse, the serving engine, as the read-only user that sees the serving tables
	@set -a; . ./.env; set +a; docker exec -it -e CLICKHOUSE_PASSWORD="$$CLICKHOUSE_EXTERNAL_PASSWORD" edp-clickhouse-1 clickhouse-client --user "$${CLICKHOUSE_EXTERNAL_USER:-insights_external}" --database lakehouse

# How the load test is run: MODE=sql asks ClickHouse directly, MODE=http goes through the insights API.
MODE ?= sql
LEVELS ?= 1,10,25,50,100
DURATION ?= 30

loadtest: ## Measure queries per second and response times of the dashboard's questions: make loadtest [MODE=sql|http] [LEVELS=1,10,25,50,100] [DURATION=30]
	@mkdir -p apps/insights/loadtest/results
	$(COMPOSE) run --rm --no-deps -v "$(CURDIR)/apps/insights/loadtest/results:/results" insights \
	  python -m loadtest --mode $(MODE) --api-url http://edp-insights-1:8000 --levels $(LEVELS) --duration $(DURATION) --output /results/$(MODE).json

psql-prod: ## Open psql on the source database
	@set -a; . ./.env; set +a; docker exec -it edp-postgres-prod-1 psql -U $$PROD_PG_USER -d $$PROD_PG_DB

traffic: ## Watch the simulated marketplace activity (the traffic service writes to the source continuously)
	$(COMPOSE) logs -f --tail 20 traffic

traffic-stop: ## Pause the simulated activity
	$(COMPOSE) stop traffic

traffic-start: ## Resume the simulated activity
	$(COMPOSE) up -d traffic

# ------------------------------------------------------------- Kafka and CDC

kafka-topics: ## List Kafka topics and how many messages each holds
	@docker exec edp-kafka-1 /opt/kafka/bin/kafka-get-offsets.sh --bootstrap-server localhost:9092 --exclude-internal-topics 2>/dev/null \
	  | awk -F: '{n[$$1] += $$3} END {for (t in n) printf "  %-42s %d\n", t, n[t]}' | sort

kafka-tail: ## Show a topic's last N messages, then follow it: make kafka-tail TOPIC=marketplace.public.orders [N=5]
	@test -n "$(TOPIC)" || { echo "Usage: make kafka-tail TOPIC=<topic> [N=5]"; exit 1; }
	@./scripts/kafka-tail.sh "$(TOPIC)" "$(N)" $(KAFKA_TAIL_ARGS)

cdc-status: ## Show the Debezium connector, how far it is behind the source, and its topics
	@echo "Connector"; docker exec edp-kafka-connect-1 curl -s localhost:8083/connectors/$(SOURCE)-cdc/status \
	  | python3 -c "import sys, json; d = json.load(sys.stdin); print('  ' + d['name'] + ': ' + d['connector']['state'] + ', task ' + ', '.join(t['state'] for t in d['tasks']))"
	@echo "Replication slot on the source"; set -a; . ./.env; set +a; \
	docker exec edp-postgres-prod-1 psql -U $$PROD_PG_USER -d $$PROD_PG_DB -Atc \
	  "SELECT '  ' || slot_name || ': active=' || active || ', state=' || COALESCE(wal_status, 'unknown') || ' (lost means Postgres dropped it), behind the source by ' || PG_SIZE_PRETTY(PG_WAL_LSN_DIFF(PG_CURRENT_WAL_LSN(), confirmed_flush_lsn)) FROM pg_replication_slots"
	@echo "Topics (messages)"; $(MAKE) --no-print-directory kafka-topics | grep -E "^  $(SOURCE)\."

# ------------------------------------------- run pipeline steps without Airflow

run-batch: ## Batch ingestion to bronze (SOURCE=marketplace)
	$(SUBMIT) $(JOBS)/ingest_batch.py --source $(SOURCE)

connector: ## Create or update the Debezium connector from sources.yml
	$(SPARK_EXEC) python3 /opt/platform/ingestion/connector.py --source $(SOURCE)

run-cdc: connector ## CDC ingestion to bronze
	$(SUBMIT) $(JOBS)/ingest_cdc.py --source $(SOURCE)

cdc-snapshot: ## Have Debezium re-read every row of a cdc table: make cdc-snapshot TABLE=orders
	@test -n "$(TABLE)" || { echo "Usage: make cdc-snapshot TABLE=<table> [SCHEMA=public]"; exit 1; }
	@echo '$(SOURCE)|{"type":"execute-snapshot","data":{"data-collections":["$(SCHEMA).$(TABLE)"],"type":"blocking"}}' \
	  | docker exec -i edp-kafka-1 /opt/kafka/bin/kafka-console-producer.sh --bootstrap-server localhost:9092 \
	      --topic $(SOURCE).signals --property parse.key=true --property 'key.separator=|'
	@echo "Snapshot of $(SCHEMA).$(TABLE) requested. Its rows arrive with the next CDC run."

run-silver: ## Build silver from bronze (ARGS=--full-refresh rebuilds it from all of bronze)
	$(SUBMIT) $(JOBS)/build_silver.py --source $(SOURCE) $(ARGS)

run-dbt: ## dbt build of gold, marts and serving, the daily marts included (needs the airflow profile; ARGS=--full-refresh rebuilds every fact from all of silver)
	docker exec edp-airflow-scheduler-1 bash -c 'cd /opt/platform/dbt && /opt/venvs/dbt/bin/dbt build --target-path /opt/platform/state/dbt/target --log-path /opt/platform/state/dbt/logs $(ARGS)'

run-maintenance: ## Compact tables and expire old snapshots
	$(SUBMIT) $(JOBS)/maintain_tables.py

dags: ## Unpause the DAGs (the nightly marts only once gold has been built)
	@for dag in ingest_$(SOURCE)_batch ingest_$(SOURCE)_cdc transform_gold maintain_lakehouse; do \
	  docker exec edp-airflow-scheduler-1 airflow dags unpause $$dag >/dev/null 2>&1 && echo "  unpaused $$dag"; \
	done
	@# Unpausing starts last night's run at once, which fails while there is no gold to read.
	@if docker exec edp-airflow-scheduler-1 airflow dags list-runs transform_gold --state success -o plain 2>/dev/null | grep -q '^transform_gold'; then \
	  docker exec edp-airflow-scheduler-1 airflow dags unpause transform_marts_daily >/dev/null 2>&1 && echo "  unpaused transform_marts_daily"; \
	else echo "  transform_marts_daily stays paused: run make dags again when transform_gold has succeeded once"; fi

dags-pause: ## Pause every DAG, so that the pipelines stay idle until make dags
	@for dag in ingest_$(SOURCE)_batch ingest_$(SOURCE)_cdc transform_gold transform_marts_daily maintain_lakehouse; do \
	  docker exec edp-airflow-scheduler-1 airflow dags pause $$dag >/dev/null 2>&1 && echo "  paused $$dag"; \
	done
