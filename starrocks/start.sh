#!/bin/bash
# Starts StarRocks in its all-in-one image: sizes the two processes, switches
# background statistics off, and looks after the root password.
set -euo pipefail

FE_CONF="$SR_HOME/fe/conf/fe.conf"
BE_CONF="$SR_HOME/be/conf/be.conf"
# Kept on the metadata volume, so it lasts as long as the password does.
PASSWORD_SET="$SR_HOME/fe/meta/.root_password_set"

# The image runs two processes. The frontend (Java) plans queries and keeps
# what it knows about the catalog; the backend (C++) reads the files and runs
# the queries. Left alone they take an 8 GB heap and 90% of the machine.
sed -i "s/-Xmx[0-9]*m/-Xmx${FE_HEAP_MB}m/" "$FE_CONF"
grep -q '^mem_limit' "$BE_CONF" || echo "mem_limit = $BE_MEM_LIMIT" >> "$BE_CONF"

# No background statistics. StarRocks would analyse every table again each
# time dbt rebuilds it, which here is every hour, and that work competes with
# the queries for the CPU. The tables it reads are small and already shaped
# for their questions.
grep -q '^enable_statistic_collect' "$FE_CONF" || printf 'enable_statistic_collect = false\nenable_auto_collect_statistics = false\n' >> "$FE_CONF"

# The root password. A new install has a root user without one, and the
# image's own start-up logs in as root to register the backend: without a
# password the first time, and with MYSQL_PWD on every start after the
# password exists. Giving it the password on the first start, or none later,
# makes it give up and stop the container.
if [ -n "${ROOT_PASSWORD:-}" ]; then
  if [ -f "$PASSWORD_SET" ]; then
    export MYSQL_PWD="$ROOT_PASSWORD"
  else
    (
      # Once the image has finished its own set-up, set the password, or
      # notice that the set-up container already did.
      until [ -f "$SR_HOME/bootstrap_done" ] && {
        mysql -h 127.0.0.1 -P 9030 -u root -e "SET PASSWORD = PASSWORD('$ROOT_PASSWORD')" ||
          MYSQL_PWD="$ROOT_PASSWORD" mysql -h 127.0.0.1 -P 9030 -u root -e "SELECT 1"
      } > /dev/null 2>&1; do
        sleep 2
      done
      touch "$PASSWORD_SET"
    ) &
  fi
fi

exec ./entrypoint.sh
