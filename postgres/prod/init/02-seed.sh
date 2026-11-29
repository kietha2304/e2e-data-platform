#!/bin/bash
# Loads the source database. Runs once, when the postgres-prod data volume is
# first created, after 01-schema.sql has created the bare tables.
#
# SEED_SCALE sets the size: 1 is the marketplace with about a million checkouts
# a year, 1.3 million orders and 35 million rows; 0.05 gives a twentieth of
# that in seconds.
#
# The work is arranged so that as much as possible runs at the same time:
#   1. One session: reference data, the calendar, users, shops, the catalogue,
#      and the checkouts, orders and order lines as they were placed, all as
#      working tables in the "seed" schema.
#   2. Four sessions side by side: what became of each order; advertising; the
#      catalogue tables; carts.
#   3. Six sessions side by side: the money on each order, and beside it the
#      tables that do not need it (status history, parcel scans, stock, reviews
#      and service, traffic).
#   4. Eleven sessions side by side: six load the tables that do need it, five
#      build the indexes of tables that are complete by now. Then the shops,
#      which carry what the other tables add up to.
#   5. Ten sessions side by side, building the other indexes, checking foreign
#      keys and gathering statistics. Loading into bare tables first and
#      indexing afterwards is several times faster than the other way round.
#   6. One session: identity counters, triggers, and dropping the seed schema.
#
# postgres/prod/checks.sql checks the result.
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

echo "seed: loading the marketplace at scale $scale"
run 10-reference.sql 11-categories.sql 12-calendar.sql 13-accounts.sql 14-catalogue.sql 15-orders.sql
step "orders placed"

together 20-lifecycle.sql 22-ads.sql 23-catalogue-tables.sql 24-carts.sql
step "orders followed through"

together 30-money.sql 31-status-history.sql 32-tracking.sql 33-inventory.sql 34-service.sql 35-traffic.sql
step "money worked out, first tables loaded"

together 40-orders.sql 41-order-items.sql 42-payments.sql 43-shipments.sql 44-settlement.sql 45-users.sql \
         80-status-history.sql 80-tracking.sql 80-inventory.sql 80-ads.sql 80-catalogue.sql
run 50-shops.sql
step "tables loaded"

run 90-constraints.sql
together 91-orders.sql 91-order-items.sql 91-status-history.sql 91-tracking.sql 91-shipments.sql \
         91-inventory.sql 91-money.sql 91-ads.sql 91-accounts.sql 91-catalogue.sql
step "indexes built and foreign keys checked"

run 99-finish.sql
rows=$("${psql[@]}" -At -c "SELECT TO_CHAR(SUM(reltuples), 'FM999,999,999') FROM pg_class WHERE relnamespace = 'public'::REGNAMESPACE AND relkind = 'r'")
step "done: about $rows rows in 58 tables"
