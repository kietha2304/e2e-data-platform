#!/usr/bin/env bash
# Create .env from .env.example, filling in a random value for every secret.
# If .env exists, nothing in it is changed: settings that .env.example has
# gained since are added at the end, so that an upgrade needs no hand editing.
set -euo pipefail

cd "$(dirname "$0")/.."

python3 - <<'PY'
import base64
import os
import re
import secrets


def fill(text: str) -> str:
    text = re.sub(r"__GENERATE_FERNET__", lambda _: base64.urlsafe_b64encode(secrets.token_bytes(32)).decode(), text)
    text = re.sub(r"__GENERATE_BASE64__", lambda _: base64.b64encode(secrets.token_bytes(32)).decode(), text)
    return re.sub(r"__GENERATE__", lambda _: secrets.token_hex(16), text)


def names(text: str) -> list[str]:
    return re.findall(r"^([A-Z][A-Z0-9_]*)=", text, re.M)


example = open(".env.example").read()

if not os.path.exists(".env"):
    with open(".env", "w") as f:
        f.write(fill(example))
    os.chmod(".env", 0o600)
    print("Wrote .env with generated secrets.")
else:
    current = open(".env").read()
    have = set(names(current))
    missing = [line for line in example.splitlines() if (m := re.match(r"([A-Z][A-Z0-9_]*)=", line)) and m[1] not in have]
    if missing:
        with open(".env", "a") as f:
            f.write(("" if current.endswith("\n") else "\n") + "\n# Added by make init: settings new in .env.example\n")
            f.write(fill("\n".join(missing)) + "\n")
        print("Added to .env: " + ", ".join(names("\n".join(missing))))
PY
