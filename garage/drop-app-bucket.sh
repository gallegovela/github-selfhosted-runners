#!/usr/bin/env bash
# Deletes the S3 bucket of one app with everything in it, and the app's
# access key: the reverse of garage/create-app-bucket.sh. IRREVERSIBLE,
# and it takes no backup.
#
# Usage (from the repo root, with the `garage` service running):
#   garage/drop-app-bucket.sh <app> [bucket]
# The bucket defaults to <app>; the key is the one named <app>. Shows
# what is about to be deleted and asks to type the bucket name again.
# The key is kept if it still has access to other buckets. If only one
# of the two (bucket, key) exists, deletes that one.
set -euo pipefail

cd "$(dirname "$0")/.."
# stdin from /dev/null: `exec` would otherwise swallow the confirmation.
garage() { docker compose exec -T -e RUST_LOG=warn garage /garage "$@" </dev/null; }
api() { garage json-api "$@"; }

# Garage only deletes empty buckets and its CLI cannot delete objects,
# so an S3 client is needed; it runs in a one-off container.
RCLONE_IMAGE=rclone/rclone:1.71.2

app="${1:?usage: $0 <app> [bucket]}"
bucket="${2:-$app}"
for name in "$app" "$bucket"; do
  if ! [[ "$name" =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]{1,61}[a-zA-Z0-9]$ ]]; then
    echo "invalid name: $name" >&2
    exit 1
  fi
done

# The JSON API is used with full IDs: the plain CLI also accepts ID
# prefixes as names. Its output is indented, one field per line.
key_id="$(api ListKeys | awk -F'"' -v n="$app" '$2=="id" {id=$4} $2=="name" && $4==n {print id}')"
if [[ "$key_id" == *$'\n'* ]]; then
  echo "several keys are named '$app'; delete them by hand with 'garage key delete <id>'" >&2
  exit 1
fi

bucket_id=""
if info="$(api GetBucketInfo "{\"globalAlias\":\"$bucket\"}" 2>&1)"; then
  bucket_id="$(awk -F'"' '/^  "id":/ {print $4}' <<<"$info")"
  objects="$(awk -F'[ ,]+' '/^  "objects":/ {print $3}' <<<"$info")"
  bytes="$(awk -F'[ ,]+' '/^  "bytes":/ {print $3}' <<<"$info")"
  key_names="$(awk -F'"' '/^      "name":/ {printf "%s%s", s, $4; s=", "}' <<<"$info")"
  aliases="$(awk '/^  "globalAliases": \[/ {on=1; next} on && /^  \]/ {on=0} on' <<<"$info" | grep -c '"')"
  if [[ -z "$bucket_id" || -z "$objects" || -z "$bytes" ]]; then
    echo "could not parse the bucket info given by garage" >&2
    exit 1
  fi
  if [[ "$aliases" != 1 ]]; then
    echo "bucket '$bucket' has other names too; remove them first with 'garage bucket unalias'" >&2
    exit 1
  fi
  if [[ -n "$key_id" && "$info" != *"\"$key_id\""* ]]; then
    echo "key '$app' has no access to bucket '$bucket': is it another app's?" >&2
    exit 1
  fi
elif [[ "$info" != *NoSuchBucket* ]]; then
  echo "$info" >&2
  exit 1
fi

# The key goes only if this bucket is the last one it can access.
drop_key=0
if [[ -n "$key_id" ]]; then
  key_info="$(api GetKeyInfo "{\"id\":\"$key_id\"}")"
  key_buckets="$(grep -c '^      "id": ' <<<"$key_info" || true)"
  if [[ "$key_buckets" == 0 || ( "$key_buckets" == 1 && -n "$bucket_id" ) ]]; then
    drop_key=1
  fi
fi

if [[ -z "$bucket_id" && "$drop_key" == 0 ]]; then
  echo "no bucket '$bucket', and no unused key '$app'" >&2
  exit 1
fi

echo "About to PERMANENTLY delete:" >&2
if [[ -n "$bucket_id" ]]; then
  echo "  bucket $bucket ($objects objects, $bytes bytes; keys with access: ${key_names:-none})" >&2
fi
if [[ "$drop_key" == 1 ]]; then
  echo "  key $app ($key_id)" >&2
elif [[ -n "$key_id" ]]; then
  echo "Key $app is kept: it has access to other buckets." >&2
fi

printf "Type '%s' to confirm: " "$bucket" >&2
read -r answer || true
if [[ "${answer:-}" != "$bucket" ]]; then
  echo "aborted, nothing deleted" >&2
  exit 1
fi

if [[ -n "$bucket_id" ]]; then
  # Temporary key: works even if the app's own key is gone or read-only.
  tmp_id=""
  cleanup() { [[ -z "$tmp_id" ]] || api DeleteKey "{\"id\":\"$tmp_id\"}" >/dev/null; }
  trap cleanup EXIT
  tmp_key="$(api CreateKey "{\"name\":\"tmp-drop-$bucket\"}")"
  tmp_id="$(awk -F'"' '/^  "accessKeyId":/ {print $4}' <<<"$tmp_key")"
  tmp_secret="$(awk -F'"' '/^  "secretAccessKey":/ {print $4}' <<<"$tmp_key")"
  api AllowBucketKey "{\"bucketId\":\"$bucket_id\",\"accessKeyId\":\"$tmp_id\",\"permissions\":{\"read\":true,\"write\":true,\"owner\":false}}" >/dev/null

  # Secrets are passed by name (-e VAR), so they do not show up in `ps`.
  RCLONE_S3_ACCESS_KEY_ID="$tmp_id" RCLONE_S3_SECRET_ACCESS_KEY="$tmp_secret" \
    docker run --rm --network gvinfra \
    -e RCLONE_S3_ACCESS_KEY_ID -e RCLONE_S3_SECRET_ACCESS_KEY \
    -e RCLONE_S3_PROVIDER=Other -e RCLONE_S3_REGION=garage \
    -e RCLONE_S3_ENDPOINT=http://shared-garage:3900 \
    -e RCLONE_S3_FORCE_PATH_STYLE=true -e RCLONE_CONFIG=/dev/null \
    "$RCLONE_IMAGE" delete ":s3:$bucket" </dev/null
  api CleanupIncompleteUploads "{\"bucketId\":\"$bucket_id\",\"olderThanSecs\":0}" >/dev/null

  # Fails if something was uploaded meanwhile: stop the app and re-run.
  api DeleteBucket "{\"id\":\"$bucket_id\"}" >/dev/null
  echo "bucket $bucket deleted"
fi
if [[ "$drop_key" == 1 ]]; then
  api DeleteKey "{\"id\":\"$key_id\"}" >/dev/null
  echo "key $app deleted"
fi
