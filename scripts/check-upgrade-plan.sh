#!/usr/bin/env bash
# Cosmovisor passes the chain-written plan name and height before swapping.
set -euo pipefail
source /root/scripts/upgrades.conf.sh

for entry in "${UPGRADES[@]}"; do
  if [ "${entry%%:*}" = "$1" ] && [ "${entry##*:}" = "$2" ]; then
    if [ "$entry" = "$GOVERNED_UPGRADE" ]; then
      # Cosmovisor has signalled the old daemon. Let it release its DB lock.
      for attempt in {1..10}; do
        if state="$("${STRUCTS_CHAIN_HEIGHT_CMD:-structs-chain-height}" --home "$DAEMON_HOME" --upgrade "$entry")"; then
          break
        fi
        sleep 1
      done
      if [ "${state:-}" != "$(($2 - 1)) scheduled" ]; then
        echo "FATAL: no matching scheduled $entry in committed state (${state:-unavailable})" >&2
        exit 1
      fi
    fi
    if [ -n "${STRUCTS_OPERATOR_PREUPGRADE:-}" ]; then
      exec "$DAEMON_HOME/cosmovisor/$STRUCTS_OPERATOR_PREUPGRADE" "$@"
    fi
    exit 0
  fi
done

echo "FATAL: chain-written plan $1 at height $2 differs from the image upgrade schedule" >&2
exit 1
