#!/bin/bash
# Configures StarRocks after it starts: the root password (on a new install),
# the external catalog "lakehouse" and the read-only users for applications.
# Safe to run again; the catalog is redefined to match this file.
set -euo pipefail

: "${STARROCKS_ROOT_PASSWORD:?Set STARROCKS_ROOT_PASSWORD in .env (run: make init)}"
: "${STARROCKS_EXTERNAL_PASSWORD:?Set STARROCKS_EXTERNAL_PASSWORD in .env}"
: "${STARROCKS_INTERNAL_PASSWORD:?Set STARROCKS_INTERNAL_PASSWORD in .env}"
: "${STARROCKS_MCP_READER_PASSWORD:?Set STARROCKS_MCP_READER_PASSWORD in .env}"
: "${POLARIS_SERVING_CLIENT_SECRET:?Set POLARIS_SERVING_CLIENT_SECRET in .env (run: make init)}"

sql() {
  MYSQL_PWD="$1" mysql --host "$STARROCKS_HOST" --port 9030 --user root --batch --silent --execute "$2"
}

# A new install has a root user with no password.
if sql "" "SELECT 1" > /dev/null 2>&1; then
  sql "" "SET PASSWORD = PASSWORD('$STARROCKS_ROOT_PASSWORD')"
  echo "  ok       root password set"
elif sql "$STARROCKS_ROOT_PASSWORD" "SELECT 1" > /dev/null 2>&1; then
  echo "  exists   root password"
else
  echo "Could not log in to StarRocks as root. Does STARROCKS_ROOT_PASSWORD in .env match?" >&2
  exit 1
fi
root() { sql "$STARROCKS_ROOT_PASSWORD" "$1"; }

# The catalog. StarRocks reads Polaris with an account that sees the gold, marts,
# serving and internal_mcp namespaces only, and reads the files with the short-lived storage
# credentials Polaris hands out for each table. It holds no storage key.
# Never add a catalog here whose account may write views: StarRocks 4.1.8 does not check
# who drops or alters a view in an external catalog, so any user could.
# Reporting scan metrics to the catalog is switched off: it is one call to
# Polaris for every query, which costs a third of the throughput and which
# nothing here reads.
root "DROP CATALOG IF EXISTS lakehouse"
root "CREATE EXTERNAL CATALOG lakehouse
COMMENT 'The gold, marts, serving and internal_mcp namespaces of the lakehouse, read through Polaris'
PROPERTIES (
  'type' = 'iceberg',
  'iceberg.catalog.type' = 'rest',
  'iceberg.catalog.uri' = '$POLARIS_URL/api/catalog',
  'iceberg.catalog.warehouse' = '$POLARIS_CATALOG',
  'iceberg.catalog.security' = 'oauth2',
  'iceberg.catalog.oauth2.credential' = '$POLARIS_SERVING_CLIENT_ID:$POLARIS_SERVING_CLIENT_SECRET',
  'iceberg.catalog.oauth2.scope' = 'PRINCIPAL_ROLE:ALL',
  'iceberg.catalog.vended-credentials-enabled' = 'true',
  'iceberg.catalog.rest-metrics-reporting-enabled' = 'false',
  'aws.s3.endpoint' = '$S3_ENDPOINT',
  'aws.s3.region' = '$S3_REGION',
  'aws.s3.enable_path_style_access' = 'true',
  'aws.s3.enable_ssl' = 'false'
)"
echo "  ok       catalog lakehouse"

# The read-only users. Each can read the namespaces named here and nothing else: the
# catalog's own account can open all four, but a user is refused the
# rest and does not see their names.
reader() {
  local user="$1" password="$2" namespace
  shift 2
  root "CREATE USER IF NOT EXISTS '$user'@'%' IDENTIFIED BY '$password'"
  root "ALTER USER '$user'@'%' IDENTIFIED BY '$password'"
  root "GRANT USAGE ON CATALOG lakehouse TO USER '$user'@'%'"
  for namespace in "$@"; do
    root "SET CATALOG lakehouse; GRANT SELECT ON ALL TABLES IN DATABASE $namespace TO USER '$user'@'%'"
  done
  # SQL clients such as DBeaver read a table's columns from here. StarRocks lists
  # in it only the tables the user may read.
  root "SET CATALOG lakehouse; GRANT SELECT ON ALL TABLES IN DATABASE information_schema TO USER '$user'@'%'"
  echo "  ok       user $user (read-only, only: $*)"
}
# For what sellers and buyers open, and for SQL clients.
reader "$STARROCKS_EXTERNAL_USER" "$STARROCKS_EXTERNAL_PASSWORD" serving
# For what the marketplace's own teams open. Gold holds personal data: names, emails
# and phone numbers in dim_users.
reader "$STARROCKS_INTERNAL_USER" "$STARROCKS_INTERNAL_PASSWORD" gold marts internal_mcp

# For the MCP server of the text-to-sql agent. internal_mcp holds views on gold without
# personal data, which the agent's own dbt project builds through Kyuubi. A view opens gold
# for this user only as far as the view shows it. Created anew every time, so the user never
# keeps a privilege from an older version of this file.
root "DROP USER IF EXISTS '$STARROCKS_MCP_READER_USER'@'%'"
reader "$STARROCKS_MCP_READER_USER" "$STARROCKS_MCP_READER_PASSWORD" internal_mcp

echo "Namespaces in the catalog, as root sees them:"
root "SHOW DATABASES FROM lakehouse" | sed 's/^/  /'
echo "StarRocks setup complete."
