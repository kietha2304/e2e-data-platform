#!/bin/bash
# Runs once, when the postgres-meta data volume is first created.
# One database and one owner role per platform application.
set -euo pipefail

create_app_db() {
  local name="$1" password="$2"
  psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres <<-SQL
    CREATE ROLE ${name} LOGIN PASSWORD '${password}';
    CREATE DATABASE ${name} OWNER ${name};
SQL
}

create_app_db polaris "$POLARIS_DB_PASSWORD"
create_app_db airflow "$AIRFLOW_DB_PASSWORD"
create_app_db datahub "$DATAHUB_DB_PASSWORD"

# Polaris keeps its tables in this schema and expects it to exist before bootstrap.
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname polaris \
  -c "CREATE SCHEMA polaris_schema AUTHORIZATION polaris;"
