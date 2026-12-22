#!/usr/bin/env bash
# Creates a database and a login role for one app, the role owning the
# database and the only non-superuser allowed to connect to it. Prints
# the connection details once: store them in the app's own config (its
# .env in DEPLOY_DIR/<app>, or a secret of its repo) -- the password is
# not kept anywhere in this repo.
#
# Usage (from the repo root, with the `postgres` service running):
#   postgres/create-app-db.sh <app>
# Both the role and the database are named <app>. Fails if either
# already exists, rather than resetting an existing app's password.
set -euo pipefail

cd "$(dirname "$0")/.."

app="${1:?usage: $0 <app>}"
# Unquoted Postgres identifier: no quoting/escaping needed anywhere.
if ! [[ "$app" =~ ^[a-z_][a-z0-9_]{0,62}$ ]]; then
  echo "invalid name (lowercase letters, digits, _; max 63): $app" >&2
  exit 1
fi

password="$(openssl rand -hex 24)"

psql() { docker compose exec -T postgres psql -U postgres -v ON_ERROR_STOP=1 -q "$@"; }

# CREATE DATABASE cannot run inside a transaction, hence separate calls.
psql -v app="$app" -v pw="$password" <<'SQL'
CREATE ROLE :"app" LOGIN PASSWORD :'pw';
SQL
psql -c "CREATE DATABASE \"$app\" OWNER \"$app\";"
psql -c "REVOKE ALL ON DATABASE \"$app\" FROM PUBLIC;"

cat <<EOF
DATABASE_URL=postgresql://$app:$password@shared-postgres:5432/$app
PGHOST=shared-postgres
PGPORT=5432
PGDATABASE=$app
PGUSER=$app
PGPASSWORD=$password
EOF
