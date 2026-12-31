#!/bin/sh
# Configures ClickHouse after it starts: the database "lakehouse", which is the Polaris catalog,
# and the accounts that read it. Safe to run again; everything is redefined to match this file.
set -eu

: "${CLICKHOUSE_ADMIN_PASSWORD:?Set CLICKHOUSE_ADMIN_PASSWORD in .env}"
: "${CLICKHOUSE_EXTERNAL_PASSWORD:?Set CLICKHOUSE_EXTERNAL_PASSWORD in .env}"
: "${CLICKHOUSE_INTERNAL_PASSWORD:?Set CLICKHOUSE_INTERNAL_PASSWORD in .env}"
: "${CLICKHOUSE_MCP_READER_PASSWORD:?Set CLICKHOUSE_MCP_READER_PASSWORD in .env}"
: "${CLICKHOUSE_MCP_WRITER_PASSWORD:?Set CLICKHOUSE_MCP_WRITER_PASSWORD in .env}"
: "${POLARIS_SERVING_CLIENT_SECRET:?Set POLARIS_SERVING_CLIENT_SECRET in .env}"

# ClickHouse's own image has no shell, so this runs in the curl image and sends each statement over
# HTTP. The administrator's password is in a file and the SQL goes in through stdin, so that neither
# shows in the list of processes.
umask 077
login=$(mktemp)
answer=$(mktemp)
trap 'rm -f "$login" "$answer"' EXIT
printf 'user = "%s:%s"\n' "$CLICKHOUSE_ADMIN_USER" "$CLICKHOUSE_ADMIN_PASSWORD" > "$login"

# Runs the one statement on stdin.
admin() {
  status=$(curl --silent --show-error --config "$login" --data-binary @- \
    --output "$answer" --write-out '%{http_code}' "http://$CLICKHOUSE_HOST:8123/")
  if [ "$status" != 200 ]; then
    # ClickHouse names the statement in some errors, so the secrets are taken out.
    sed -e "s/$POLARIS_SERVING_CLIENT_SECRET/***/g" -e "s/BY '[^']*'/BY '***'/g" "$answer" >&2
    exit 1
  fi
}

# The lakehouse. ClickHouse reads Polaris with an account that opens the gold, marts and serving
# namespaces only, and reads the files with the short-lived storage credentials Polaris hands out
# for each table. It holds no storage key. A table is called lakehouse.`gold.dim_shops`: the
# namespace is part of the table's name. SHOW TABLES asks for the tables of every namespace, so Polaris
# lets the account see the names of the others too (polaris/setup.sh). Dropping the database forgets
# the catalog and no table.
echo "DROP DATABASE IF EXISTS lakehouse" | admin
admin <<SQL
CREATE DATABASE lakehouse
ENGINE = DataLakeCatalog('$POLARIS_URL/api/catalog')
SETTINGS
  catalog_type = 'rest',
  warehouse = '$POLARIS_CATALOG',
  oauth_server_uri = '$POLARIS_URL/api/catalog/v1/oauth/tokens',
  auth_scope = 'PRINCIPAL_ROLE:ALL',
  catalog_credential = '$POLARIS_SERVING_CLIENT_ID:$POLARIS_SERVING_CLIENT_SECRET',
  vended_credentials = true,
  storage_endpoint = '$S3_ENDPOINT/$LAKEHOUSE_BUCKET',
  region = '$S3_REGION'
COMMENT 'The gold, marts and serving namespaces of the lakehouse, read through Polaris'
SQL
# The views the text-to-sql agent reads. Its own dbt project builds them.
admin <<SQL
CREATE DATABASE IF NOT EXISTS internal_mcp COMMENT 'Views for the text-to-sql agent, without personal data'
SQL
echo "  ok       databases lakehouse and internal_mcp"

# How every account below runs its queries.
#  - join_use_nulls, prefer_column_name_to_alias, cast_keep_nullable: as in standard SQL. ClickHouse
#    would otherwise fill the missing side of an outer join with 0 and '', read a column's name as an
#    alias of the query, and fail to cast a NULL.
#  - iceberg_metadata_staleness_ms: a table's current version is looked up in Polaris once a minute,
#    not for every query. The pipelines load every ten minutes at most.
#  - readonly = 2: no writes, whatever is granted. Settings can be changed, which SQL clients do when
#    they connect, but the limits not past their maximum.
#  - readonly = 1: no settings either, but for the time limit.
# A profile is changed in place. Replacing one would take it away from the accounts that use it.
profile() {
  echo "CREATE SETTINGS PROFILE IF NOT EXISTS $1" | admin
  { echo "ALTER SETTINGS PROFILE $1 SETTINGS"; cat; } | admin
}
profile standard_sql <<SQL
  join_use_nulls = 1,
  prefer_column_name_to_alias = 1,
  cast_keep_nullable = 1,
  iceberg_metadata_staleness_ms = 60000,
  max_memory_usage = $CLICKHOUSE_QUERY_MEMORY MAX $CLICKHOUSE_QUERY_MEMORY
SQL
profile reader <<SQL
  PROFILE standard_sql, max_execution_time = 60 MAX 300, readonly = 2
SQL
profile strict_reader <<SQL
  PROFILE standard_sql, max_execution_time = 30 MAX 120 CHANGEABLE_IN_READONLY, readonly = 1
SQL
echo "  ok       settings profiles"

# An account starts from nothing every time, so it never keeps a privilege from an older version of
# this file.
account() {
  echo "CREATE USER OR REPLACE $1 IDENTIFIED WITH sha256_password BY '$2' SETTINGS PROFILE '$3'" | admin
}
may_read() {
  user="$1"
  shift
  for namespace in "$@"; do
    # The dot is part of the prefix: serving. is not serving_old.
    echo "GRANT SELECT ON lakehouse.\`$namespace.\`* TO $user" | admin
  done
}

# For what sellers and buyers open, and for SQL clients.
account "$CLICKHOUSE_EXTERNAL_USER" "$CLICKHOUSE_EXTERNAL_PASSWORD" reader
may_read "$CLICKHOUSE_EXTERNAL_USER" serving
echo "  ok       user $CLICKHOUSE_EXTERNAL_USER (read-only: serving)"

# For what the marketplace's own teams open. Gold holds personal data: names, emails and phone
# numbers in dim_users.
account "$CLICKHOUSE_INTERNAL_USER" "$CLICKHOUSE_INTERNAL_PASSWORD" reader
may_read "$CLICKHOUSE_INTERNAL_USER" gold marts
echo "GRANT SELECT ON internal_mcp.* TO $CLICKHOUSE_INTERNAL_USER" | admin
echo "  ok       user $CLICKHOUSE_INTERNAL_USER (read-only: gold, marts, internal_mcp)"

# For the text-to-sql agent, one account that writes and one that reads.
# The writer is for its dbt project, which builds the views in internal_mcp. It can add, replace and
# drop views there and nothing else. It reads the tables too: the views run as this account, so they
# open a table for the reader only as far as the view shows it.
account "$CLICKHOUSE_MCP_WRITER_USER" "$CLICKHOUSE_MCP_WRITER_PASSWORD" standard_sql
may_read "$CLICKHOUSE_MCP_WRITER_USER" gold marts serving
echo "GRANT SELECT, CREATE VIEW, DROP VIEW ON internal_mcp.* TO $CLICKHOUSE_MCP_WRITER_USER" | admin
echo "GRANT SHOW TABLES ON lakehouse.* TO $CLICKHOUSE_MCP_WRITER_USER" | admin
echo "  ok       user $CLICKHOUSE_MCP_WRITER_USER (reads gold, marts and serving, writes the views in internal_mcp)"
# The reader is for its MCP server. It can read the views and nothing else.
account "$CLICKHOUSE_MCP_READER_USER" "$CLICKHOUSE_MCP_READER_PASSWORD" strict_reader
echo "GRANT SELECT ON internal_mcp.* TO $CLICKHOUSE_MCP_READER_USER" | admin
echo "  ok       user $CLICKHOUSE_MCP_READER_USER (read-only: internal_mcp)"

echo "ClickHouse setup complete."
