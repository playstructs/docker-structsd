#!/usr/bin/env bash
# Cosmovisor passes the chain-written plan name and height before swapping.
set -euo pipefail
source /root/scripts/upgrades.conf.sh

for entry in "${UPGRADES[@]}"; do
  if [ "${entry%%:*}" = "$1" ] && [ "${entry##*:}" = "$2" ]; then
    exit 0
  fi
done

echo "FATAL: chain-written plan $1 at height $2 differs from the image upgrade schedule" >&2
exit 1
