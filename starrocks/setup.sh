#!/bin/bash
# Configures StarRocks after it starts: the root password (on a new install),
# the external catalog "lakehouse" and the read-only user for applications.
# Safe to run again; the catalog is redefined to match this file.
set -euo pipefail

: "${STARROCKS_ROOT_PASSWORD:?Set STARROCKS_ROOT_PASSWORD in .env (run: make init)}"
: "${STARROCKS_APP_PASSWORD:?Set STARROCKS_APP_PASSWORD in .env (run: make init)}"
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

# The catalog. StarRocks reads Polaris with an account that sees the gold,
# marts and serving namespaces only, and reads the files with the short-lived storage
# credentials Polaris hands out for each table. It holds no storage key.
# Reporting scan metrics to the catalog is switched off: it is one call to
# Polaris for every query, which costs a third of the throughput and which
# nothing here reads.
root "DROP CATALOG IF EXISTS lakehouse"
root "CREATE EXTERNAL CATALOG lakehouse
COMMENT 'The gold, marts and serving tables of the lakehouse, read through Polaris'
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

# Applications log in as this user. It can read the catalog and nothing else.
root "CREATE USER IF NOT EXISTS '$STARROCKS_APP_USER'@'%' IDENTIFIED BY '$STARROCKS_APP_PASSWORD'"
root "ALTER USER '$STARROCKS_APP_USER'@'%' IDENTIFIED BY '$STARROCKS_APP_PASSWORD'"
root "GRANT USAGE ON CATALOG lakehouse TO USER '$STARROCKS_APP_USER'@'%'"
root "SET CATALOG lakehouse; GRANT SELECT ON ALL TABLES IN ALL DATABASES TO USER '$STARROCKS_APP_USER'@'%'"
echo "  ok       user $STARROCKS_APP_USER (read-only)"

echo "Namespaces StarRocks can see:"
root "SHOW DATABASES FROM lakehouse" | sed 's/^/  /'
echo "StarRocks setup complete."
