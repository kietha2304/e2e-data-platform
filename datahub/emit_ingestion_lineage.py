"""Tell DataHub how ingestion connects the source database to the lakehouse.

The Spark ingestion jobs do not report lineage themselves, but the mapping is
fully described by ingestion/sources.yml, so this script derives it from there:

  batch table   postgres table -> bronze table -> silver table
  cdc table     postgres table -> Kafka topic  -> bronze change table -> silver table

dbt reports the rest (silver -> gold -> marts) through its own recipe.

Usage:  python emit_ingestion_lineage.py
"""

from __future__ import annotations

import os
import re

import yaml
from datahub.emitter.mce_builder import make_dataset_urn
from datahub.emitter.mcp import MetadataChangeProposalWrapper
from datahub.emitter.rest_emitter import DatahubRestEmitter
from datahub.metadata.schema_classes import DatasetLineageTypeClass, UpstreamClass, UpstreamLineageClass

CONFIG_PATH = os.environ.get("INGESTION_CONFIG", "/opt/platform/ingestion/sources.yml")
ENV = "PROD"


def lineage(downstream: str, upstream: str, kind: str) -> MetadataChangeProposalWrapper:
    return MetadataChangeProposalWrapper(
        entityUrn=downstream,
        aspect=UpstreamLineageClass(upstreams=[UpstreamClass(dataset=upstream, type=kind)]),
    )


def main() -> None:
    with open(CONFIG_PATH) as f:
        sources = yaml.safe_load(f)["sources"]

    emitter = DatahubRestEmitter(os.environ["DATAHUB_GMS_URL"])
    edges = 0
    for name, source in sources.items():
        database = re.fullmatch(r"jdbc:postgresql://[^/]+/([^?]+).*", os.environ[source["jdbc_url_env"]]).group(1)
        schema = source.get("schema", "public")
        topic_prefix = source.get("topic_prefix", name)

        for table, spec in source["tables"].items():
            origin = make_dataset_urn("postgres", f"{database}.{schema}.{table}", ENV)
            silver = make_dataset_urn("iceberg", f"silver.{name}_{table}", ENV)

            if spec.get("method", "batch") == "cdc":
                topic = make_dataset_urn("kafka", f"{topic_prefix}.{schema}.{table}", ENV)
                bronze = make_dataset_urn("iceberg", f"bronze.{name}_{table}_cdc", ENV)
                steps = [(topic, origin, DatasetLineageTypeClass.COPY), (bronze, topic, DatasetLineageTypeClass.COPY)]
            else:
                bronze = make_dataset_urn("iceberg", f"bronze.{name}_{table}", ENV)
                steps = [(bronze, origin, DatasetLineageTypeClass.COPY)]
            steps.append((silver, bronze, DatasetLineageTypeClass.TRANSFORMED))

            for downstream, upstream, kind in steps:
                emitter.emit(lineage(downstream, upstream, kind))
                edges += 1

    emitter.flush()
    print(f"Emitted {edges} lineage edge(s) for {len(sources)} source(s).")


if __name__ == "__main__":
    main()
