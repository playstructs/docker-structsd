#!/usr/bin/env bash
# Idempotent reconciler for $STRUCTS_PATH/cosmovisor/current.
#
# Runs on every container start, after binaries are staged and before
# `cosmovisor run`. It points `cosmovisor/current` at the binary that must
# execute the next block, derived from the height the application has actually
# committed (read from data/application.db) and the plan heights in
# upgrades.conf.sh.
#
# Cosmovisor normally swaps the binary in-process at "UPGRADE NEEDED". If the
# container restarts instead, this script selects the correct binary from
# committed state. It also moves `current` backwards if it is
# ahead of the chain, because executing blocks with a post-upgrade binary
# before the upgrade height commits a non-canonical app hash.
#
# data/upgrade-info.json is never used to choose the binary. A file naming a
# plan whose height has not been reached yet is moved aside: x/upgrade only
# writes that file at the plan height, so a future height means it was staged
# by something else (for example cosmovisor add-batch-upgrade).
set -euo pipefail

: "${STRUCTS_PATH:=/root/.structs}"
: "${STRUCTS_CHAIN_HEIGHT_CMD:=structs-chain-height}"

CONF_FILE="$(dirname "$0")/upgrades.conf.sh"
if [ ! -f "$CONF_FILE" ]; then
  echo "FATAL: missing $CONF_FILE" >&2
  exit 1
fi
# shellcheck disable=SC1090
source "$CONF_FILE"

DATA_INFO="$STRUCTS_PATH/data/upgrade-info.json"
COSMOVISOR_DIR="$STRUCTS_PATH/cosmovisor"
CURRENT_LINK="$COSMOVISOR_DIR/current"

# Name of the last upgrade whose height is <= the given block height, or empty
# for the genesis binary.
upgrade_for_height() {
  local height="$1"
  local picked="" entry
  for entry in "${UPGRADES[@]}"; do
    if [ "$height" -ge "${entry##*:}" ]; then
      picked="${entry%%:*}"
    fi
  done
  echo "$picked"
}

plan_height() {
  local name="$1" entry
  for entry in "${UPGRADES[@]}"; do
    if [ "${entry%%:*}" = "$name" ]; then
      echo "${entry##*:}"
      return 0
    fi
  done
  return 1
}

is_integer() {
  case "$1" in
    ''|*[!0-9]*) return 1 ;;
    *) return 0 ;;
  esac
}

# Committed application height. If it cannot be read, leave everything as it
# is and refuse startup: the existing link may also be the wrong binary.
height_err="$(mktemp)"
trap 'rm -f "$height_err"' EXIT
if ! app_height="$("$STRUCTS_CHAIN_HEIGHT_CMD" --home "$STRUCTS_PATH" 2>"$height_err")" || ! is_integer "$app_height"; then
  echo "FATAL: could not read committed chain height (${app_height:-no output}: $(cat "$height_err")); leaving cosmovisor/current unchanged and refusing startup" >&2
  exit 1
fi
if [[ ! "$app_height" =~ ^(0|[1-9][0-9]*)$ ]] || [ "${#app_height}" -gt 19 ] \
  || { [ "${#app_height}" -eq 19 ] && [[ "$app_height" > 9223372036854775806 ]]; }; then
  echo "FATAL: committed chain height is outside the supported next-block range" >&2
  exit 1
fi
next_height=$((app_height + 1))

required="$(upgrade_for_height "$next_height")"
if [ -n "$required" ]; then
  expected="upgrades/${required}"
else
  expected="genesis"
fi

if [ ! -x "$COSMOVISOR_DIR/$expected/bin/structsd" ]; then
  echo "FATAL: block ${next_height} requires ${expected} but $COSMOVISOR_DIR/$expected/bin/structsd is missing" >&2
  exit 1
fi

if [ -f "$DATA_INFO" ]; then
  data_name="$(jq -r '.name // empty' "$DATA_INFO" 2>/dev/null || true)"
  data_height="$(jq -r '.height // empty' "$DATA_INFO" 2>/dev/null || true)"
  if [ -z "$data_name" ] || ! is_integer "$data_height"; then
    echo "WARN: $DATA_INFO is not a valid upgrade plan; ignoring it" >&2
  elif [ "$data_height" -gt "$next_height" ]; then
    quarantined="${DATA_INFO}.premature-${data_name}-at-${app_height}"
    mv -f "$DATA_INFO" "$quarantined"
    echo "Moved premature $DATA_INFO (plan ${data_name} at ${data_height}, chain at ${app_height}) to $quarantined"
  elif ! plan_height "$data_name" >/dev/null; then
    echo "WARN: chain requested upgrade '${data_name}' at height ${data_height}, which this image does not know. The node will halt until the image is updated." >&2
  elif [ "$data_height" != "$(plan_height "$data_name")" ]; then
    echo "FATAL: chain-written plan ${data_name} height ${data_height} differs from the image upgrade schedule" >&2
    exit 1
  elif [ "$data_name" != "$required" ]; then
    # A restart at H-1 can precede the old binary writing the new plan.
    # Cosmovisor treats a different name on disk as a pending switch, even
    # when that plan was applied long ago.
    quarantined="${DATA_INFO}.stale-${data_name}-at-${app_height}"
    mv -f "$DATA_INFO" "$quarantined"
    echo "Moved superseded $DATA_INFO to $quarantined"
  fi
fi

current_target=""
if [ -L "$CURRENT_LINK" ]; then
  current_target="$(readlink "$CURRENT_LINK")"
fi

if [ "$current_target" != "$expected" ]; then
  if ! ln -sfn "$expected" "$CURRENT_LINK"; then
    echo "FATAL: failed to update $CURRENT_LINK -> $expected" >&2
    exit 1
  fi
  echo "Reconciled cosmovisor/current -> ${expected} (was: ${current_target:-none}, committed height: ${app_height})"
  previous="${current_target#upgrades/}"
  if [ "$previous" != "$current_target" ] && plan_height "$previous" >/dev/null \
    && [ "$(plan_height "$previous")" -gt "$next_height" ]; then
    echo "WARN: cosmovisor/current was ahead of the chain (${previous} activates at $(plan_height "$previous"))." >&2
    echo "WARN: If the node executed blocks with that binary, its state is not canonical and blocksync will fail with 'wrong Block.Header.AppHash'." >&2
    echo "WARN: Recover with the container stopped: $COSMOVISOR_DIR/$expected/bin/structsd rollback --home $STRUCTS_PATH" >&2
  fi
else
  echo "cosmovisor/current -> ${expected} (committed height: ${app_height})"
fi

# Cosmovisor compares current/upgrade-info.json with data/upgrade-info.json to
# decide whether an upgrade is still pending, so keep it naming the selected
# upgrade. Prefer the chain-written plan when it matches.
if [ -n "$required" ]; then
  dest_info="$COSMOVISOR_DIR/$expected/upgrade-info.json"
  dest_name=""
  dest_height=""
  if [ -f "$dest_info" ]; then
    dest_name="$(jq -r '.name // empty' "$dest_info" 2>/dev/null || true)"
    dest_height="$(jq -r '.height // empty' "$dest_info" 2>/dev/null || true)"
  fi
  if [ "$dest_name" != "$required" ] || [ "$dest_height" != "$(plan_height "$required")" ]; then
    if [ -f "$DATA_INFO" ] && [ "$(jq -r '.name // empty' "$DATA_INFO" 2>/dev/null || true)" = "$required" ]; then
      cp "$DATA_INFO" "$dest_info"
    else
      jq -n --arg name "$required" --argjson height "$(plan_height "$required")" \
        '{name: $name, time: "0001-01-01T00:00:00Z", height: $height}' > "$dest_info"
    fi
    echo "Wrote $dest_info for ${required}"
  fi
fi
