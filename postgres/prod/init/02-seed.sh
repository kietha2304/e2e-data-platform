#!/bin/bash
# Loads the source database. Runs once, when the postgres-prod data volume is
# first created, after 01-schema.sql has created the bare tables.
#
# SEED_SCALE sets the size: 1 is the medium-sized retailer with about a million
# orders and 15 million rows; 0.05 gives a twentieth of that in seconds.
#
# The work is arranged so that as much as possible runs at the same time:
#   1. One session: reference data, catalogue, customers, and the orders as
#      working tables in the "seed" schema.
#   2. Seven sessions side by side, each loading a few tables from them.
#   3. Nine sessions side by side, building indexes, checking foreign keys
#      and gathering statistics. Loading into bare tables first and indexing
#      afterwards is several times faster than the other way round.
#   4. One session: identity counters, triggers, and dropping the seed schema.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
scale="${SEED_SCALE:-1}"
psql=(psql -X -q -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB")
started=$SECONDS

# run FILE...: the files in one session, after the session settings.
run() {
  local args=(-v "scale=$scale" -f "$here/sql/00-session.sql") file
  for file in "$@"; do args+=(-f "$here/sql/$file"); done
  "${psql[@]}" "${args[@]}" > /dev/null
}

# together FILE...: each file in a session of its own, all at once.
together() {
  local pids=() file pid failed=0
  for file in "$@"; do run "$file" & pids+=("$!"); done
  for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
  return "$failed"
}

step() { echo "seed: $1 ($((SECONDS - started))s)"; }

# Settings for the load only. Without them Postgres stops every few seconds
# for a checkpoint, and autovacuum starts work on tables that are still filling.
restore_settings() {
  "${psql[@]}" > /dev/null <<-SQL || true
	ALTER SYSTEM RESET max_wal_size;
	ALTER SYSTEM RESET checkpoint_timeout;
	ALTER SYSTEM RESET autovacuum;
	SELECT PG_RELOAD_CONF();
	SQL
}
trap restore_settings EXIT
"${psql[@]}" > /dev/null <<-SQL
	ALTER SYSTEM SET max_wal_size = '24GB';
	ALTER SYSTEM SET checkpoint_timeout = '1h';
	ALTER SYSTEM SET autovacuum = off;
	SELECT PG_RELOAD_CONF();
	SQL

echo "seed: loading the shop at scale $scale"
run 10-reference.sql 11-catalogue.sql 12-customers.sql 13-orders.sql
step "orders generated"

together 20-orders.sql 21-status-history.sql 22-payments.sql 23-shipments.sql \
         24-carts.sql 25-inventory.sql 26-service.sql
step "tables loaded"

run 90-constraints.sql
together 91-orders.sql 91-order-items.sql 91-status-history.sql 91-payments.sql 91-shipments.sql \
         91-carts.sql 91-inventory.sql 91-customers.sql 91-catalogue.sql
step "indexes built and foreign keys checked"

run 99-finish.sql
rows=$("${psql[@]}" -At -c "SELECT TO_CHAR(SUM(reltuples), 'FM999,999,999') FROM pg_class WHERE relnamespace = 'public'::REGNAMESPACE AND relkind = 'r'")
step "done: about $rows rows in 27 tables"
