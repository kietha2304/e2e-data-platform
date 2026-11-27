"""Add to DataHub what its ingestion recipes cannot know.

The recipes in datahub/recipes read each system on its own: the source
database, Kafka, the lakehouse catalog, dbt. This script adds what connects
them and who is responsible for them, from the files in this repository.

  organisation   Domains, teams, people and tags, from datahub/metadata/catalog.yml.

  datasets       For every table in ingestion/sources.yml:
                   - lineage from the source table through Kafka and bronze to
                     silver, column by column
                   - the domain, owner, tags and glossary terms of the source
                     table and of its copies
                   - the relationships between silver tables, from the foreign
                     keys of the source database
                 For every gold and marts model, from the files dbt wrote:
                   - its domain, owner and layer tag
                   - the relationships between models, from the dbt
                     relationship tests, so each is declared once

dbt itself reports the lineage from silver to gold and marts, and the model
and column descriptions, through its own recipe.

Usage:  python enrich_catalog.py organisation | datasets
"""

from __future__ import annotations

import argparse
import json
import os
import re
import time
from pathlib import Path

import psycopg2
import yaml
from datahub.emitter.mce_builder import (
    make_dataset_urn,
    make_domain_urn,
    make_group_urn,
    make_schema_field_urn,
    make_tag_urn,
    make_term_urn,
    make_user_urn,
)
from datahub.emitter.mcp import MetadataChangeProposalWrapper
from datahub.emitter.rest_emitter import DatahubRestEmitter
from datahub.ingestion.graph.client import DataHubGraph, DatahubClientConfig
from datahub.metadata.schema_classes import (
    AuditStampClass,
    CorpGroupInfoClass,
    CorpUserInfoClass,
    DatasetLineageTypeClass,
    DomainPropertiesClass,
    DomainsClass,
    EditableSchemaFieldInfoClass,
    EditableSchemaMetadataClass,
    ERModelRelationshipCardinalityClass,
    ERModelRelationshipKeyClass,
    ERModelRelationshipPropertiesClass,
    FineGrainedLineageClass,
    FineGrainedLineageDownstreamTypeClass,
    FineGrainedLineageUpstreamTypeClass,
    GlobalTagsClass,
    GlossaryTermAssociationClass,
    GlossaryTermsClass,
    GroupMembershipClass,
    OwnerClass,
    OwnershipClass,
    OwnershipTypeClass,
    RelationshipFieldMappingClass,
    SchemaMetadataClass,
    TagAssociationClass,
    TagPropertiesClass,
    UpstreamClass,
    UpstreamLineageClass,
)

SOURCES_PATH = os.environ.get("INGESTION_CONFIG", "/opt/platform/ingestion/sources.yml")
CATALOG_PATH = os.environ.get("CATALOG_CONFIG", "/opt/platform/datahub/metadata/catalog.yml")
DBT_MANIFEST = os.environ.get("DBT_MANIFEST", "/opt/platform/state/dbt/target/manifest.json")
ENV = "PROD"
ACTOR = "urn:li:corpuser:datahub"

# Who owns each stage of a source table's way into the lakehouse.
SOURCE_OWNER = "shop-engineering"
PLATFORM_OWNER = "data-platform"


class Catalog:
    """Collects metadata and sends it to DataHub."""

    def __init__(self) -> None:
        server = os.environ["DATAHUB_GMS_URL"]
        self.emitter = DatahubRestEmitter(server)
        self.graph = DataHubGraph(DatahubClientConfig(server=server))
        self.sent = 0

    def put(self, urn: str, aspect) -> None:
        self.emitter.emit(MetadataChangeProposalWrapper(entityUrn=urn, aspect=aspect))
        self.sent += 1

    def field_paths(self, dataset: str) -> dict[str, str]:
        """Column name -> the path DataHub knows the column by.

        Tables read from the lakehouse catalog have longer, typed paths than
        tables read from Postgres, and metadata sticks only to the exact path.
        Empty if DataHub has not seen the dataset yet.
        """
        schema = self.graph.get_aspect(dataset, SchemaMetadataClass)
        if schema is None:
            return {}
        return {field.fieldPath.split(".")[-1]: field.fieldPath for field in schema.fields}


def audit() -> AuditStampClass:
    return AuditStampClass(time=int(time.time() * 1000), actor=ACTOR)


def owned_by(team: str, kind: str = OwnershipTypeClass.TECHNICAL_OWNER) -> OwnershipClass:
    return OwnershipClass(owners=[OwnerClass(owner=make_group_urn(team), type=kind)])


def tagged(*tags: str) -> GlobalTagsClass:
    return GlobalTagsClass(tags=[TagAssociationClass(tag=make_tag_urn(tag)) for tag in tags])


def terms(*ids: str) -> GlossaryTermsClass:
    return GlossaryTermsClass(terms=[GlossaryTermAssociationClass(urn=make_term_urn(i)) for i in ids], auditStamp=audit())


# --------------------------------------------------------------- organisation

def organisation(catalog: Catalog, config: dict) -> None:
    for domain_id, domain in config["domains"].items():
        catalog.put(make_domain_urn(domain_id), DomainPropertiesClass(name=domain["name"], description=domain["description"]))

    for tag, description in config["tags"].items():
        catalog.put(make_tag_urn(tag), TagPropertiesClass(name=tag, description=description))

    members: dict[str, list[str]] = {team: [] for team in config["teams"]}
    for login, person in config["people"].items():
        members[person["team"]].append(login)
        catalog.put(
            make_user_urn(login),
            CorpUserInfoClass(
                active=True, displayName=person["name"], fullName=person["name"],
                title=person["title"], email=f"{login}@example.com",
            ),
        )
        catalog.put(make_user_urn(login), GroupMembershipClass(groups=[make_group_urn(person["team"])]))

    for team_id, team in config["teams"].items():
        logins = [make_user_urn(login) for login in members[team_id]]
        catalog.put(
            make_group_urn(team_id),
            # The first person listed for a team leads it.
            CorpGroupInfoClass(displayName=team["name"], description=team["description"],
                               admins=logins[:1], members=logins, groups=[]),
        )
    print(f"Organisation: {len(config['domains'])} domains, {len(config['teams'])} teams, "
          f"{len(config['people'])} people, {len(config['tags'])} tags.")


# ------------------------------------------------------------ source database

def read_source(jdbc_url: str, user: str, password: str, schema: str) -> tuple[dict, list]:
    """Columns of every table, and the single-column foreign keys between them."""
    host, port, database = re.fullmatch(r"jdbc:postgresql://([^:/]+)(?::(\d+))?/([^?]+).*", jdbc_url).groups()
    with psycopg2.connect(host=host, port=port or 5432, dbname=database, user=user, password=password) as connection:
        with connection.cursor() as cursor:
            cursor.execute(
                "SELECT table_name, column_name FROM information_schema.columns "
                "WHERE table_schema = %s ORDER BY table_name, ordinal_position",
                (schema,),
            )
            columns: dict[str, list[str]] = {}
            for table, column in cursor.fetchall():
                columns.setdefault(table, []).append(column)
            cursor.execute(
                """
                SELECT child.relname, child_column.attname, parent.relname, parent_column.attname
                FROM pg_constraint AS c
                JOIN pg_class AS child ON child.oid = c.conrelid
                JOIN pg_class AS parent ON parent.oid = c.confrelid
                JOIN pg_namespace AS n ON n.oid = child.relnamespace
                JOIN pg_attribute AS child_column ON child_column.attrelid = c.conrelid AND child_column.attnum = c.conkey[1]
                JOIN pg_attribute AS parent_column ON parent_column.attrelid = c.confrelid AND parent_column.attnum = c.confkey[1]
                WHERE c.contype = 'f' AND n.nspname = %s AND CARDINALITY(c.conkey) = 1
                ORDER BY 1, 2
                """,
                (schema,),
            )
            return columns, cursor.fetchall()


def relationship(catalog: Catalog, child: str, child_column: str, parent: str, parent_column: str, label: str) -> None:
    """Many rows of `child` point at one row of `parent`."""
    key = re.sub(r"[^A-Za-z0-9_.-]", "_", label)
    urn = f"urn:li:erModelRelationship:{key}"
    catalog.put(urn, ERModelRelationshipKeyClass(id=key))
    catalog.put(
        urn,
        ERModelRelationshipPropertiesClass(
            name=label, source=child, destination=parent,
            relationshipFieldMappings=[RelationshipFieldMappingClass(sourceField=child_column, destinationField=parent_column)],
            cardinality=ERModelRelationshipCardinalityClass.N_ONE,
            created=audit(), lastModified=audit(),
        ),
    )


def column_metadata(catalog: Catalog, dataset: str, table: str, config: dict) -> None:
    """Tag personal data and link glossary terms, column by column."""
    paths = catalog.field_paths(dataset)
    fields = []
    for column, path in paths.items():
        is_pii = column in config.get("pii_columns", {}).get(table, [])
        term = config.get("column_terms", {}).get(f"{table}.{column}")
        if is_pii or term:
            fields.append(EditableSchemaFieldInfoClass(
                fieldPath=path,
                globalTags=tagged("pii") if is_pii else None,
                glossaryTerms=terms(term) if term else None,
            ))
    if fields:
        catalog.put(dataset, EditableSchemaMetadataClass(editableSchemaFieldInfo=fields, created=audit(), lastModified=audit()))


def field_lineage(upstream: str, upstream_columns: list[str], downstream: str, downstream_column: str,
                  upstream_paths: dict, downstream_paths: dict) -> FineGrainedLineageClass:
    return FineGrainedLineageClass(
        upstreamType=FineGrainedLineageUpstreamTypeClass.FIELD_SET,
        upstreams=[make_schema_field_urn(upstream, upstream_paths.get(c, c)) for c in upstream_columns],
        downstreamType=FineGrainedLineageDownstreamTypeClass.FIELD,
        downstreams=[make_schema_field_urn(downstream, downstream_paths.get(downstream_column, downstream_column))],
    )


def source_tables(catalog: Catalog, config: dict) -> None:
    with open(SOURCES_PATH) as f:
        sources = yaml.safe_load(f)["sources"]

    tables = 0
    for name, source in sources.items():
        jdbc_url = os.environ[source["jdbc_url_env"]]
        database = re.fullmatch(r"jdbc:postgresql://[^/]+/([^?]+).*", jdbc_url).group(1)
        schema = source.get("schema", "public")
        topic_prefix = source.get("topic_prefix", name)
        columns, foreign_keys = read_source(jdbc_url, os.environ[source["user_env"]], os.environ[source["password_env"]], schema)

        silver_of = {table: make_dataset_urn("iceberg", f"silver.{name}_{table}", ENV) for table in source["tables"]}

        for table, spec in source["tables"].items():
            is_cdc = spec.get("method", "batch") == "cdc"
            method = "cdc" if is_cdc else "batch"
            origin = make_dataset_urn("postgres", f"{database}.{schema}.{table}", ENV)
            bronze = make_dataset_urn("iceberg", f"bronze.{name}_{table}{'_cdc' if is_cdc else ''}", ENV)
            silver = silver_of[table]
            origin_paths, bronze_paths, silver_paths = (catalog.field_paths(d) for d in (origin, bronze, silver))
            table_columns = columns.get(table, [])

            # Lineage, table to table and column to column.
            if is_cdc:
                # Bronze holds each row as JSON in "after". It has two upstreams:
                # the Kafka topic for changes, and the source table itself, which
                # the first load reads directly.
                topic = make_dataset_urn("kafka", f"{topic_prefix}.{schema}.{table}", ENV)
                catalog.put(topic, UpstreamLineageClass(upstreams=[UpstreamClass(dataset=origin, type=DatasetLineageTypeClass.COPY)]))
                catalog.put(bronze, UpstreamLineageClass(
                    upstreams=[UpstreamClass(dataset=topic, type=DatasetLineageTypeClass.COPY),
                               UpstreamClass(dataset=origin, type=DatasetLineageTypeClass.COPY)],
                    fineGrainedLineages=[field_lineage(origin, table_columns, bronze, "after", origin_paths, bronze_paths)]
                    if table_columns else None,
                ))
                silver_fields = [field_lineage(bronze, ["after"], silver, c, bronze_paths, silver_paths) for c in table_columns]
            else:
                catalog.put(bronze, UpstreamLineageClass(
                    upstreams=[UpstreamClass(dataset=origin, type=DatasetLineageTypeClass.COPY)],
                    fineGrainedLineages=[field_lineage(origin, [c], bronze, c, origin_paths, bronze_paths) for c in table_columns] or None,
                ))
                silver_fields = [field_lineage(bronze, [c], silver, c, bronze_paths, silver_paths) for c in table_columns]
            catalog.put(silver, UpstreamLineageClass(
                upstreams=[UpstreamClass(dataset=bronze, type=DatasetLineageTypeClass.TRANSFORMED)],
                fineGrainedLineages=silver_fields or None,
            ))

            # Domain, owner, tags and glossary terms.
            domain = config["source_tables"].get(table)
            term = config.get("table_terms", {}).get(table)
            stages = [(origin, SOURCE_OWNER, []), (bronze, PLATFORM_OWNER, ["bronze", method]), (silver, PLATFORM_OWNER, ["silver", method])]
            if is_cdc:
                stages.append((topic, PLATFORM_OWNER, ["cdc"]))
            for dataset, owner, tags in stages:
                if domain:
                    catalog.put(dataset, DomainsClass(domains=[make_domain_urn(domain)]))
                catalog.put(dataset, owned_by(owner))
                if tags:
                    catalog.put(dataset, tagged(*tags))
            if term:
                for dataset in (origin, silver):
                    catalog.put(dataset, terms(term))
            for dataset in (origin, silver):
                column_metadata(catalog, dataset, table, config)
            tables += 1

        # Silver has no foreign keys of its own; it inherits the source's.
        linked = 0
        for child, child_column, parent, parent_column in foreign_keys:
            if child in silver_of and parent in silver_of:
                relationship(catalog, silver_of[child], child_column, silver_of[parent], parent_column,
                             f"silver.{name}_{child}.{child_column} -> silver.{name}_{parent}.{parent_column}")
                linked += 1
        print(f"Source {name}: {tables} table(s) with lineage, owners and domains; {linked} relationship(s) between silver tables.")


# ------------------------------------------------------------- gold and marts

def models(catalog: Catalog) -> None:
    manifest_path = Path(DBT_MANIFEST)
    if not manifest_path.exists():
        print(f"{manifest_path} does not exist yet; gold and marts are skipped until dbt has run.")
        return
    nodes = json.loads(manifest_path.read_text())["nodes"]

    datasets = {}
    for node_id, node in nodes.items():
        if node["resource_type"] != "model" or node["config"].get("materialized") == "ephemeral":
            continue
        dataset = make_dataset_urn("iceberg", f"{node['schema']}.{node['name']}", ENV)
        datasets[node_id] = (dataset, f"{node['schema']}.{node['name']}")
        meta = node["config"].get("meta") or node.get("meta") or {}
        if meta.get("domain"):
            catalog.put(dataset, DomainsClass(domains=[make_domain_urn(meta["domain"])]))
        if meta.get("owner"):
            # Gold is owned by the people who model it, a mart by the team it serves.
            kind = OwnershipTypeClass.BUSINESS_OWNER if node["schema"] == "marts" else OwnershipTypeClass.TECHNICAL_OWNER
            catalog.put(dataset, owned_by(meta["owner"], kind))
        catalog.put(dataset, tagged(node["schema"]))

    linked = 0
    for node in nodes.values():
        test = node.get("test_metadata") or {}
        if node["resource_type"] != "test" or test.get("name") != "relationships":
            continue
        arguments = test["kwargs"]
        parent_name = re.search(r"ref\('([^']+)'\)", arguments["to"]).group(1)
        parent = next((d for i, d in datasets.items() if nodes[i]["name"] == parent_name), None)
        child = datasets.get(node.get("attached_node"))
        if parent and child:
            relationship(catalog, child[0], arguments["column_name"], parent[0], arguments["field"],
                         f"{child[1]}.{arguments['column_name']} -> {parent[1]}.{arguments['field']}")
            linked += 1
    print(f"dbt: {len(datasets)} model(s) with owners and domains; {linked} relationship(s) from relationship tests.")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("what", choices=["organisation", "datasets"])
    args = parser.parse_args()

    with open(CATALOG_PATH) as f:
        config = yaml.safe_load(f)
    catalog = Catalog()
    if args.what == "organisation":
        organisation(catalog, config)
    else:
        source_tables(catalog, config)
        models(catalog)
    catalog.emitter.flush()
    print(f"Sent {catalog.sent} update(s) to DataHub.")


if __name__ == "__main__":
    main()
