#!/usr/bin/env bash
# Creates an S3 bucket and an access key for one app, with that key
# allowed to read, write and own only that bucket. Prints the
# credentials once: store them in the app's own config (its .env in
# DEPLOY_DIR/<app>, or a secret of its repo) -- they are not kept
# anywhere in this repo.
#
# Usage (from the repo root, with the `garage` service running and its
# layout initialised, see garage/init-layout.sh):
#   garage/create-app-bucket.sh <app> [bucket]
# The bucket defaults to <app>; the key is named <app>.
set -euo pipefail

cd "$(dirname "$0")/.."
garage() { docker compose exec -T -e RUST_LOG=warn garage /garage "$@"; }

app="${1:?usage: $0 <app> [bucket]}"
bucket="${2:-$app}"
# S3 bucket naming rules (lowercase, digits, hyphens, 3-63 chars).
if ! [[ "$bucket" =~ ^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$ ]]; then
  echo "invalid bucket name: $bucket" >&2
  exit 1
fi

if garage key info "$app" >/dev/null 2>&1; then
  echo "key '$app' already exists; not creating a new one" >&2
else
  garage key create "$app" >/dev/null
fi
if ! garage bucket info "$bucket" >/dev/null 2>&1; then
  garage bucket create "$bucket" >/dev/null
fi
garage bucket allow --read --write --owner "$bucket" --key "$app" >/dev/null

key_info="$(garage key info --show-secret "$app")"
key_id="$(awk '/^Key ID:/ {print $3}' <<<"$key_info")"
secret="$(awk '/^Secret key:/ {print $3}' <<<"$key_info")"

cat <<EOF
S3_ENDPOINT=http://shared-garage:3900
S3_REGION=garage
S3_BUCKET=$bucket
S3_ACCESS_KEY_ID=$key_id
S3_SECRET_ACCESS_KEY=$secret
S3_FORCE_PATH_STYLE=true
EOF
