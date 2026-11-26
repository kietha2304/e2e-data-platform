# syntax=docker/dockerfile:1
#
# Builds the two custom images. Both get the same Spark distribution, the same
# extra jars and the same Java and Python versions, so a job submitted from
# Airflow runs against a cluster that matches it exactly.
#
#   --target spark     Spark master and worker
#   --target kyuubi    The SQL endpoint: Kyuubi on top of the Spark image
#   --target airflow   Airflow, with spark-submit, dbt and the DataHub CLI

ARG SPARK_VERSION=4.1.4
ARG AIRFLOW_VERSION=3.4.0
ARG PYTHON_VERSION=3.12
ARG JAVA_VERSION=21
ARG KYUUBI_VERSION=1.12.0

FROM eclipse-temurin:${JAVA_VERSION}-jre AS jre

# ---------------------------------------------------------------------------
# Spark distribution plus the jars the platform needs on every classpath.
# ---------------------------------------------------------------------------
FROM apache/spark:${SPARK_VERSION} AS spark-dist
ARG SPARK_VERSION
ARG ICEBERG_VERSION=1.12.0
ARG POSTGRES_JDBC_VERSION=42.7.15
# Versions the Spark Kafka connector is built against (from its POM).
ARG KAFKA_CLIENTS_VERSION=3.9.1
ARG COMMONS_POOL2_VERSION=2.12.1
USER root
RUN set -eux; \
    spark_minor="${SPARK_VERSION%.*}"; \
    maven="https://repo1.maven.org/maven2"; \
    cd /opt/spark/jars; \
    for path in \
      "org/apache/iceberg/iceberg-spark-runtime-${spark_minor}_2.13/${ICEBERG_VERSION}/iceberg-spark-runtime-${spark_minor}_2.13-${ICEBERG_VERSION}.jar" \
      "org/apache/iceberg/iceberg-aws-bundle/${ICEBERG_VERSION}/iceberg-aws-bundle-${ICEBERG_VERSION}.jar" \
      "org/postgresql/postgresql/${POSTGRES_JDBC_VERSION}/postgresql-${POSTGRES_JDBC_VERSION}.jar" \
      "org/apache/spark/spark-sql-kafka-0-10_2.13/${SPARK_VERSION}/spark-sql-kafka-0-10_2.13-${SPARK_VERSION}.jar" \
      "org/apache/spark/spark-token-provider-kafka-0-10_2.13/${SPARK_VERSION}/spark-token-provider-kafka-0-10_2.13-${SPARK_VERSION}.jar" \
      "org/apache/kafka/kafka-clients/${KAFKA_CLIENTS_VERSION}/kafka-clients-${KAFKA_CLIENTS_VERSION}.jar" \
      "org/apache/commons/commons-pool2/${COMMONS_POOL2_VERSION}/commons-pool2-${COMMONS_POOL2_VERSION}.jar" \
    ; do \
      curl -fsSL --retry 3 -O "${maven}/${path}"; \
    done; \
    rm -rf /opt/spark/examples /opt/spark/R /opt/spark/tests /opt/spark/data /opt/spark/work-dir; \
    chmod -R a+rX /opt/spark

# ---------------------------------------------------------------------------
# Spark image
# ---------------------------------------------------------------------------
FROM python:${PYTHON_VERSION}-slim-bookworm AS spark
RUN apt-get update \
 && apt-get install -y --no-install-recommends curl procps tini \
 && rm -rf /var/lib/apt/lists/* \
 && pip install --no-cache-dir pyyaml==6.0.4
# Same uid and group as the Airflow image's user, so files on volumes the two
# images share (streaming checkpoints) are writable from both.
RUN useradd --uid 50000 --gid 0 --create-home --shell /bin/bash spark
COPY --from=jre /opt/java/openjdk /opt/java/openjdk
COPY --from=spark-dist /opt/spark /opt/spark
ENV JAVA_HOME=/opt/java/openjdk \
    SPARK_HOME=/opt/spark \
    PYSPARK_PYTHON=python3 \
    PATH=/opt/spark/bin:/opt/java/openjdk/bin:$PATH
RUN mkdir -p /opt/spark/work /opt/spark/logs /opt/platform/state/checkpoints \
 && chown -R spark:0 /opt/spark/work /opt/spark/logs /opt/platform/state
USER spark
WORKDIR /opt/spark/work
ENTRYPOINT ["tini", "--"]

# ---------------------------------------------------------------------------
# Airflow image
# ---------------------------------------------------------------------------
FROM apache/airflow:${AIRFLOW_VERSION}-python${PYTHON_VERSION} AS airflow
ARG AIRFLOW_VERSION
ARG PYTHON_VERSION
ARG DATAHUB_CLI_VERSION=1.9.0
# Cosmos turns each dbt model and test into its own Airflow task.
ARG COSMOS_VERSION=1.16.0
ARG DBT_CORE_VERSION=1.12.7
ARG DBT_SPARK_VERSION=1.11.1
USER root
COPY --from=jre /opt/java/openjdk /opt/java/openjdk
COPY --from=spark-dist /opt/spark /opt/spark
RUN mkdir -p /opt/venvs /opt/platform/state/checkpoints /opt/platform/state/dbt \
 && chown -R airflow:0 /opt/venvs /opt/platform/state
ENV JAVA_HOME=/opt/java/openjdk \
    SPARK_HOME=/opt/spark \
    PYSPARK_PYTHON=python3 \
    PATH=/opt/spark/bin:/opt/java/openjdk/bin:$PATH
USER airflow

# Airflow's own environment: the Spark provider (spark-submit operator), the
# DataHub plugin and Cosmos, held to the versions Airflow tests against.
#
# Two pins are dropped because the DataHub client needs other versions:
#   Deprecated  Airflow's list has 3.x, DataHub requires < 2. Airflow itself only
#               needs >= 1.2.13, so pip picks a 1.x release that satisfies both.
#   sqlglot     Not installed in the Airflow image; DataHub pins its own version.
# Re-check both when upgrading Airflow or DataHub.
RUN curl -fsSL "https://raw.githubusercontent.com/apache/airflow/constraints-${AIRFLOW_VERSION}/constraints-${PYTHON_VERSION}.txt" \
      | grep -viE '^(deprecated|sqlglot)==' > /tmp/constraints.txt \
 && pip install --no-cache-dir \
      "apache-airflow==${AIRFLOW_VERSION}" \
      apache-airflow-providers-apache-spark \
      "acryl-datahub-airflow-plugin==${DATAHUB_CLI_VERSION}" \
      "astronomer-cosmos==${COSMOS_VERSION}" \
      --constraint /tmp/constraints.txt \
 && rm /tmp/constraints.txt \
 && pip check

# dbt and the DataHub CLI each get their own virtualenv, so their dependencies
# cannot conflict with Airflow's. DAGs call them by full path.
RUN python -m venv /opt/venvs/dbt \
 && uv pip install --no-cache --python /opt/venvs/dbt/bin/python \
      "dbt-core==${DBT_CORE_VERSION}" "dbt-spark[PyHive]==${DBT_SPARK_VERSION}"
RUN python -m venv /opt/venvs/datahub \
 && uv pip install --no-cache --python /opt/venvs/datahub/bin/python \
      "acryl-datahub[datahub-rest,postgres,iceberg,dbt,kafka]==${DATAHUB_CLI_VERSION}"

# ---------------------------------------------------------------------------
# Kyuubi image: the SQL endpoint that dbt and SQL clients connect to.
# Kyuubi on top of the Spark image, so it submits its queries with exactly
# the Spark and the jars the rest of the platform uses.
# ---------------------------------------------------------------------------
FROM apache/kyuubi:${KYUUBI_VERSION} AS kyuubi-dist

FROM spark AS kyuubi
COPY --from=kyuubi-dist --chown=spark:0 /opt/kyuubi /opt/kyuubi
ENV KYUUBI_HOME=/opt/kyuubi \
    PATH=/opt/kyuubi/bin:$PATH
WORKDIR /opt/kyuubi
