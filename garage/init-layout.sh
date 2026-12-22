#!/usr/bin/env bash
# One-time setup of the single-node Garage cluster: assigns the node a
# zone and capacity and applies that layout. Until this runs, Garage is
# up but rejects every S3 request. Safe to re-run: it does nothing once
# a layout has been applied.
#
# Usage (from the repo root, with the `garage` service running):
#   garage/init-layout.sh [capacity]     # capacity defaults to $GARAGE_CAPACITY or 100G
set -euo pipefail

cd "$(dirname "$0")/.."
garage() { docker compose exec -T -e RUST_LOG=warn garage /garage "$@"; }

capacity="${1:-${GARAGE_CAPACITY:-100G}}"

if garage layout show | grep -q 'Current cluster layout version: [1-9]'; then
  echo "Layout already applied, nothing to do:"
  garage status
  exit 0
fi

node_id="$(garage node id -q | cut -d@ -f1)"
garage layout assign -z dc1 -c "$capacity" "$node_id"
garage layout apply --version 1
garage status
