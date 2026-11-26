#!/bin/sh
# Configures Polaris after it starts: catalog, namespaces, roles, service accounts.
# Safe to run again; anything that already exists is left as it is.
set -eu

MGMT="$POLARIS_URL/api/management/v1"
CAT="$POLARIS_URL/api/catalog/v1"

TOKEN=$(curl -sS --fail-with-body "$CAT/oauth/tokens" \
  --user "$POLARIS_ROOT_CLIENT_ID:$POLARIS_ROOT_CLIENT_SECRET" \
  -H "Polaris-Realm: $POLARIS_REALM" \
  -d grant_type=client_credentials -d scope=PRINCIPAL_ROLE:ALL |
  sed -n 's/.*"access_token":"\([^"]*\)".*/\1/p')
[ -n "$TOKEN" ] || { echo "Could not get a token from Polaris." >&2; exit 1; }

# call METHOD URL [JSON_BODY]
# Succeeds on 2xx and on 409 (already exists); fails on anything else.
call() {
  method="$1" url="$2" body="${3:-}"
  if [ -n "$body" ]; then
    code=$(curl -sS -o /tmp/response -w '%{http_code}' -X "$method" "$url" \
      -H "Authorization: Bearer $TOKEN" -H "Polaris-Realm: $POLARIS_REALM" \
      -H 'Content-Type: application/json' -d "$body")
  else
    code=$(curl -sS -o /tmp/response -w '%{http_code}' -X "$method" "$url" \
      -H "Authorization: Bearer $TOKEN" -H "Polaris-Realm: $POLARIS_REALM")
  fi
  case "$code" in
    2*) echo "  ok       $method ${url#"$POLARIS_URL"}" ;;
    409) echo "  exists   $method ${url#"$POLARIS_URL"}" ;;
    *) echo "  FAILED   $method ${url#"$POLARIS_URL"} -> HTTP $code" >&2; cat /tmp/response >&2; echo >&2; exit 1 ;;
  esac
}

echo "Catalog"
call POST "$MGMT/catalogs" '{
  "catalog": {
    "name": "'"$POLARIS_CATALOG"'",
    "type": "INTERNAL",
    "readOnly": false,
    "properties": {"default-base-location": "s3://'"$LAKEHOUSE_BUCKET"'/warehouse"},
    "storageConfigInfo": {
      "storageType": "S3",
      "allowedLocations": ["s3://'"$LAKEHOUSE_BUCKET"'/"],
      "endpoint": "'"$S3_ENDPOINT"'",
      "pathStyleAccess": true,
      "region": "'"$S3_REGION"'"
    }
  }
}'

# "default" is where JDBC sessions land when no schema is given; it must exist.
echo "Namespaces"
for ns in default bronze silver gold marts; do
  call POST "$CAT/$POLARIS_CATALOG/namespaces" '{"namespace": ["'"$ns"'"]}'
done

# Two levels of role, as Polaris requires: catalog roles hold privileges on the
# catalog; principal roles are what accounts are given.
echo "Roles"
ROLES="$MGMT/catalogs/$POLARIS_CATALOG/catalog-roles"
call POST "$ROLES" '{"catalogRole": {"name": "content_admin"}}'
call PUT "$ROLES/content_admin/grants" '{"grant": {"type": "catalog", "privilege": "CATALOG_MANAGE_CONTENT"}}'

call POST "$ROLES" '{"catalogRole": {"name": "content_reader"}}'
for privilege in NAMESPACE_LIST NAMESPACE_READ_PROPERTIES TABLE_LIST TABLE_READ_PROPERTIES TABLE_READ_DATA VIEW_LIST VIEW_READ_PROPERTIES; do
  call PUT "$ROLES/content_reader/grants" '{"grant": {"type": "catalog", "privilege": "'"$privilege"'"}}'
done

call POST "$MGMT/principal-roles" '{"principalRole": {"name": "lakehouse_rw"}}'
call POST "$MGMT/principal-roles" '{"principalRole": {"name": "lakehouse_ro"}}'
call PUT "$MGMT/principal-roles/lakehouse_rw/catalog-roles/$POLARIS_CATALOG" '{"catalogRole": {"name": "content_admin"}}'
call PUT "$MGMT/principal-roles/lakehouse_ro/catalog-roles/$POLARIS_CATALOG" '{"catalogRole": {"name": "content_reader"}}'

# Polaris generates credentials when an account is created. The reset call
# replaces them with the fixed values from .env so other services can use them.
echo "Service accounts"
call POST "$MGMT/principals" '{"principal": {"name": "svc_engine"}, "credentialRotationRequired": false}'
call POST "$MGMT/principals/svc_engine/reset" '{"clientId": "'"$POLARIS_ENGINE_CLIENT_ID"'", "clientSecret": "'"$POLARIS_ENGINE_CLIENT_SECRET"'"}'
call PUT "$MGMT/principals/svc_engine/principal-roles" '{"principalRole": {"name": "lakehouse_rw"}}'

call POST "$MGMT/principals" '{"principal": {"name": "svc_reader"}, "credentialRotationRequired": false}'
call POST "$MGMT/principals/svc_reader/reset" '{"clientId": "'"$POLARIS_READER_CLIENT_ID"'", "clientSecret": "'"$POLARIS_READER_CLIENT_SECRET"'"}'
call PUT "$MGMT/principals/svc_reader/principal-roles" '{"principalRole": {"name": "lakehouse_ro"}}'

echo "Polaris setup complete."
