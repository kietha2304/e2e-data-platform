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

  -- One row that Debezium updates every minute (heartbeat.action.query in
  -- ingestion/connector.py). A replication slot only moves forward when a
  -- change in a published table passes through it. While the captured tables
  -- are quiet, log written for any other table piles up behind the slot, and
  -- past max_slot_wal_keep_size Postgres drops the slot and CDC stops. This
  -- row is that change. It is in the publication and not in sources.yml, so
  -- nothing is ingested from it.
  CREATE TABLE cdc_heartbeat (
    id SMALLINT PRIMARY KEY,
    beat_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
  );
  COMMENT ON TABLE cdc_heartbeat IS 'One row, updated every minute by the CDC connector so that its replication slot keeps moving while the captured tables are quiet. Not business data.';
  COMMENT ON COLUMN cdc_heartbeat.id IS 'Always 1.';
  COMMENT ON COLUMN cdc_heartbeat.beat_at IS 'When the connector last updated the row.';
  INSERT INTO cdc_heartbeat (id) VALUES (1);
  GRANT SELECT, UPDATE ON cdc_heartbeat TO ${CDC_DB_USER};

  -- Tables Debezium may read. Add a table here (ALTER PUBLICATION ... ADD TABLE)
  -- before listing it as cdc in ingestion/sources.yml.
  CREATE PUBLICATION edp_cdc FOR TABLE
    carts, cart_items, checkouts, orders, order_items, order_status_history, payments, refunds,
    shipments, returns, return_items, inventory_levels, cdc_heartbeat;
SQL
