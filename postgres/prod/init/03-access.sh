#!/bin/bash
# Runs once, when the postgres-prod data volume is first created.
# Creates the application account, the two accounts the platform reads with,
# and the CDC publication.
set -euo pipefail

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" <<-SQL
  -- The application itself: reads and writes its own tables. Used by the
  -- traffic service, which stands in for the real application.
  CREATE ROLE ${APP_DB_USER} LOGIN PASSWORD '${APP_DB_PASSWORD}';
  GRANT CONNECT ON DATABASE ${POSTGRES_DB} TO ${APP_DB_USER};
  GRANT USAGE ON SCHEMA public TO ${APP_DB_USER};
  GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO ${APP_DB_USER};
  GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO ${APP_DB_USER};

  -- Batch ingestion: read-only.
  CREATE ROLE ${INGEST_DB_USER} LOGIN PASSWORD '${INGEST_DB_PASSWORD}';
  GRANT CONNECT ON DATABASE ${POSTGRES_DB} TO ${INGEST_DB_USER};
  GRANT USAGE ON SCHEMA public TO ${INGEST_DB_USER};
  GRANT SELECT ON ALL TABLES IN SCHEMA public TO ${INGEST_DB_USER};
  ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO ${INGEST_DB_USER};

  -- CDC: replication plus read access for the initial snapshot.
  CREATE ROLE ${CDC_DB_USER} LOGIN REPLICATION PASSWORD '${CDC_DB_PASSWORD}';
  GRANT CONNECT ON DATABASE ${POSTGRES_DB} TO ${CDC_DB_USER};
  GRANT USAGE ON SCHEMA public TO ${CDC_DB_USER};
  GRANT SELECT ON ALL TABLES IN SCHEMA public TO ${CDC_DB_USER};
  ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO ${CDC_DB_USER};

  -- Tables Debezium may read. Add a table here (ALTER PUBLICATION ... ADD TABLE)
  -- before listing it as cdc in ingestion/sources.yml.
  CREATE PUBLICATION edp_cdc FOR TABLE
    carts, cart_items, orders, order_items, order_status_history, payments, refunds,
    shipments, returns, return_items, inventory_levels;
SQL
