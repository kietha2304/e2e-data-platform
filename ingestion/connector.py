"""Keep a source's Debezium connector in line with ingestion/sources.yml.

Creates the connector if it is missing, updates it if the list of cdc tables
changed, and fails if the connector is not running afterwards. Safe to run
before every CDC ingestion.

A table added to an existing connector is captured from that moment on. The
rows it already holds are loaded by the first run of spark/jobs/ingest_cdc.py.

Usage:  python connector.py --source marketplace
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request

import yaml

CONFIG_PATH = os.environ.get("INGESTION_CONFIG", "/opt/platform/ingestion/sources.yml")
CONNECT_URL = os.environ.get("KAFKA_CONNECT_URL", "http://kafka-connect:8083")


def connector_config(name: str, source: dict) -> dict:
    """The Debezium Postgres connector settings for one source."""
    jdbc_url = os.environ[source["jdbc_url_env"]]
    match = re.fullmatch(r"jdbc:postgresql://([^:/]+)(?::(\d+))?/([^?]+).*", jdbc_url)
    if not match:
        raise ValueError(f"Cannot parse host, port and database from {source['jdbc_url_env']}")
    host, port, database = match.group(1), match.group(2) or "5432", match.group(3)

    schema = source.get("schema", "public")
    cdc = source.get("cdc", {})
    tables = [t for t, spec in source["tables"].items() if spec.get("method") == "cdc"]
    if not tables:
        raise ValueError(f"Source {name} has no cdc tables")

    return {
        "connector.class": "io.debezium.connector.postgresql.PostgresConnector",
        "tasks.max": "1",
        "database.hostname": host,
        "database.port": port,
        "database.dbname": database,
        # Resolved by the Kafka Connect worker from its own environment.
        "database.user": f"${{env:{cdc['user_env']}}}",
        "database.password": f"${{env:{cdc['password_env']}}}",
        "plugin.name": "pgoutput",
        # The publication is created by a database administrator, not by Debezium.
        "publication.name": cdc["publication"],
        "publication.autocreate.mode": "disabled",
        "slot.name": cdc["slot_name"],
        "topic.prefix": source.get("topic_prefix", name),
        "table.include.list": ",".join(f"{schema}.{t}" for t in sorted(tables)),
        # Changes only. The rows a table already holds are loaded by
        # spark/jobs/ingest_cdc.py, straight from the database and in parallel,
        # which is far quicker than sending them through Kafka one by one.
        "snapshot.mode": "no_data",
        # build_silver.py depends on these three encodings.
        "decimal.handling.mode": "string",
        "time.precision.mode": "connect",
        "tombstones.on.delete": "false",
        # Keeps the replication slot moving while the captured tables are quiet.
        # Every minute Debezium updates one row of a table that is in the
        # publication but not in the include list above: the change travels
        # through the slot and is then dropped. Without it, log written for
        # other tables piles up behind the slot until Postgres invalidates it.
        "heartbeat.interval.ms": "60000",
        "heartbeat.action.query": f"UPDATE {schema}.{cdc.get('heartbeat_table', 'cdc_heartbeat')} SET beat_at = NOW() WHERE id = 1",
        # Listens for commands on a Kafka topic. `make cdc-snapshot` uses it to
        # have Debezium re-read a whole table, should bronze ever need it again.
        "signal.enabled.channels": "kafka",
        "signal.kafka.topic": f"{source.get('topic_prefix', name)}.signals",
        "signal.kafka.bootstrap.servers": os.environ.get("KAFKA_BOOTSTRAP_SERVERS", "kafka:9092"),
    }


def request(method: str, path: str, body: dict | None = None) -> dict:
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(
        f"{CONNECT_URL}{path}", data=data, method=method, headers={"Content-Type": "application/json"}
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as response:
            return json.loads(response.read() or b"{}")
    except urllib.error.HTTPError as error:
        raise RuntimeError(f"{method} {path} -> HTTP {error.code}: {error.read().decode()[:500]}") from None


def wait_until_running(connector: str, timeout_seconds: int = 90) -> None:
    deadline = time.monotonic() + timeout_seconds
    status = {}
    while time.monotonic() < deadline:
        try:
            status = request("GET", f"/connectors/{connector}/status")
        except RuntimeError:
            status = {}  # not registered yet
        states = [status.get("connector", {}).get("state")] + [t["state"] for t in status.get("tasks", [])]
        if len(states) > 1 and all(s == "RUNNING" for s in states):
            return
        if "FAILED" in states:
            break
        time.sleep(3)
    traces = [t.get("trace", "")[:1500] for t in status.get("tasks", []) if t.get("state") == "FAILED"]
    raise RuntimeError(f"Connector {connector} is not running: {json.dumps(status)[:500]}\n" + "\n".join(traces))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--source", required=True)
    parser.add_argument("--print", action="store_true", help="print the config and exit without applying it")
    args = parser.parse_args()

    with open(CONFIG_PATH) as f:
        source = yaml.safe_load(f)["sources"][args.source]
    connector = f"{args.source}-cdc"
    config = connector_config(args.source, source)

    if args.print:
        print(json.dumps(config, indent=2))
        return

    # PUT creates the connector or replaces its config; unchanged config is a no-op.
    request("PUT", f"/connectors/{connector}/config", config)
    wait_until_running(connector)
    print(f"Connector {connector} is running, capturing: {config['table.include.list']}")


if __name__ == "__main__":
    try:
        main()
    except Exception as error:  # noqa: BLE001 - report and exit non-zero
        print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(1)
