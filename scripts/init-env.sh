#!/usr/bin/env bash
# Create .env from .env.example, filling in a random value for every secret.
# Refuses to overwrite an existing .env.
set -euo pipefail

cd "$(dirname "$0")/.."

if [[ -f .env ]]; then
  echo ".env already exists; leaving it untouched." >&2
  exit 0
fi

python3 - <<'PY'
import base64
import re
import secrets

text = open(".env.example").read()
text = re.sub(r"__GENERATE_FERNET__", lambda _: base64.urlsafe_b64encode(secrets.token_bytes(32)).decode(), text)
text = re.sub(r"__GENERATE_BASE64__", lambda _: base64.b64encode(secrets.token_bytes(32)).decode(), text)
text = re.sub(r"__GENERATE__", lambda _: secrets.token_hex(16), text)
open(".env", "w").write(text)
PY

chmod 600 .env
echo "Wrote .env with generated secrets."
