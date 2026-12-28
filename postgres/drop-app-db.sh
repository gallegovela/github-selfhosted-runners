#!/usr/bin/env bash
# Deletes the database and the login role of one app: the reverse of
# postgres/create-app-db.sh. IRREVERSIBLE, and it takes no backup.
#
# Usage (from the repo root, with the `postgres` service running):
#   postgres/drop-app-db.sh <app>
# Shows what is about to be deleted and asks to type the name again.
# Open connections to the database are terminated. If only one of the
# two (database, role) exists, deletes that one.
set -euo pipefail

cd "$(dirname "$0")/.."

app="${1:?usage: $0 <app>}"
# Same rule as create-app-db.sh: no quoting/escaping needed anywhere.
if ! [[ "$app" =~ ^[a-z_][a-z0-9_]{0,62}$ ]]; then
  echo "invalid name (lowercase letters, digits, _; max 63): $app" >&2
  exit 1
fi
case "$app" in
  postgres|template0|template1)
    echo "refusing to delete a system database: $app" >&2
    exit 1
    ;;
esac

# stdin from /dev/null: `exec` would otherwise swallow the confirmation.
psql() { docker compose exec -T postgres psql -U postgres -v ON_ERROR_STOP=1 -qAt "$@" </dev/null; }

has_db="$(psql -c "SELECT count(*) FROM pg_database WHERE datname = '$app';")"
has_role="$(psql -c "SELECT count(*) FROM pg_roles WHERE rolname = '$app';")"
if [[ "$has_db" == 0 && "$has_role" == 0 ]]; then
  echo "no database or role named '$app'" >&2
  exit 1
fi

echo "About to PERMANENTLY delete:" >&2
if [[ "$has_db" == 1 ]]; then
  size="$(psql -c "SELECT pg_size_pretty(pg_database_size('$app'));")"
  conns="$(psql -c "SELECT count(*) FROM pg_stat_activity WHERE datname = '$app';")"
  echo "  database $app ($size, $conns open connections)" >&2
fi
if [[ "$has_role" == 1 ]]; then
  echo "  role $app" >&2
fi

printf "Type '%s' to confirm: " "$app" >&2
read -r answer || true
if [[ "${answer:-}" != "$app" ]]; then
  echo "aborted, nothing deleted" >&2
  exit 1
fi

# DROP DATABASE cannot run inside a transaction, hence separate calls.
if [[ "$has_db" == 1 ]]; then
  psql -c "DROP DATABASE \"$app\" WITH (FORCE);"
  echo "database $app deleted"
fi
# Fails, listing them, if the role still owns objects in other databases.
if [[ "$has_role" == 1 ]]; then
  psql -c "DROP ROLE \"$app\";"
  echo "role $app deleted"
fi
