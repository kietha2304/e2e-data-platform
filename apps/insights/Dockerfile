# syntax=docker/dockerfile:1
#
# One small image for the insights app: the three pages and the APIs behind
# them. It carries the load test and the script that builds the development
# stand-in too, so none of them needs anything installed on the host:
#
#   (default)                          the app on port 8000
#   python -m loadtest --mode sql      the load test (see README.md)
#   python -m dev.create_stand_in      rebuild the stand-in tables

ARG PYTHON_VERSION=3.12
FROM python:${PYTHON_VERSION}-slim-bookworm

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /app

# Dependencies first: this layer is rebuilt only when the pins change.
COPY requirements.txt .
RUN pip install --no-cache-dir --disable-pip-version-check -r requirements.txt

COPY app/ app/
COPY internal/ internal/
COPY loadtest/ loadtest/
COPY dev/ dev/

# The app needs no privileges and writes nothing inside the image.
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin insights
USER insights

EXPOSE 8000

# Healthy when the API answers and can reach the engine. The image has no
# curl, so Python asks.
HEALTHCHECK --interval=15s --timeout=5s --start-period=10s --retries=3 \
  CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/healthz', timeout=4)"]

# The number of worker processes comes from WEB_CONCURRENCY (uvicorn reads it
# itself; one when unset). No access log: at load-test rates a line per
# request costs more than the request.
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--no-access-log"]
