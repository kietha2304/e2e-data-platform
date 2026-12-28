#!/usr/bin/env bash
# Check that .env, which holds every setting and secret, exists. The repository
# has no template for it: copy it from an existing install.
set -euo pipefail

cd "$(dirname "$0")/.."

if [[ ! -f .env ]]; then
  echo "No .env found. Copy it from an existing install; the repository has no template for it." >&2
  exit 1
fi
