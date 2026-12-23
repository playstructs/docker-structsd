#!/usr/bin/env bash
set -euo pipefail

# Idempotent chain + docker config (also used by the network-config compose service).
bash /root/scripts/network-config.sh

if ! [ -f "$STRUCTS_PATH/status/network" ]; then
  echo "Network configuration failed"
  exit 1
fi

# Defaults (also set in the Dockerfile ENV; re-asserted here so this script
# is safe to run standalone or with overridden envs).
: "${DAEMON_NAME:=structsd}"
: "${DAEMON_HOME:=$STRUCTS_PATH}"
: "${DAEMON_RESTART_AFTER_UPGRADE:=true}"
: "${DAEMON_ALLOW_DOWNLOAD_BINARIES:=false}"
: "${UNSAFE_SKIP_BACKUP:=true}"

# Single source of truth for known upgrades. Adding a new upgrade is a one-line
# edit to upgrades.conf.sh plus an install-upgrade-binary.sh line in Dockerfile.
CONF_FILE="/root/scripts/upgrades.conf.sh"
if [ ! -f "$CONF_FILE" ]; then
  echo "FATAL: $CONF_FILE missing — image is stale or built without the upgrades config. Rebuild the image." >&2
  exit 1
fi
# shellcheck disable=SC1091
source "$CONF_FILE"

# Derived arrays.
KNOWN_UPGRADES=()
for entry in "${UPGRADES[@]}"; do
  KNOWN_UPGRADES+=("${entry%%:*}")
done

GENESIS_SRC="/opt/structs/cosmovisor/genesis/bin/structsd"
GENESIS_DST_DIR="$STRUCTS_PATH/cosmovisor/genesis/bin"
CURRENT_LINK="$STRUCTS_PATH/cosmovisor/current"
BATCH_FILE="$STRUCTS_PATH/data/upgrade-info.json.batch"

echo "Staging cosmovisor binaries into $STRUCTS_PATH/cosmovisor"
mkdir -p "$GENESIS_DST_DIR"

# Cosmovisor v1.7+ refuses to start unless $DAEMON_HOME/data already exists.
# The daemon itself populates this directory on first block.
mkdir -p "$STRUCTS_PATH/data"

# Compare contents before copying. A restart at the upgrade boundary should
# repair changed files without rewriting the entire binary history.
install -C -m 0755 "$GENESIS_SRC" "$GENESIS_DST_DIR/structsd"

for upgrade_name in "${KNOWN_UPGRADES[@]}"; do
  src="/opt/structs/cosmovisor/upgrades/${upgrade_name}/bin/structsd"
  dst_dir="$STRUCTS_PATH/cosmovisor/upgrades/${upgrade_name}/bin"
  mkdir -p "$dst_dir"
  install -C -m 0755 "$src" "$dst_dir/structsd"
done

# Pre-flight: fail fast if any binary is missing before cosmovisor starts.
if [ ! -x "$GENESIS_DST_DIR/structsd" ]; then
  echo "FATAL: missing genesis binary at $GENESIS_DST_DIR/structsd" >&2
  exit 1
fi
for upgrade_name in "${KNOWN_UPGRADES[@]}"; do
  bin="$STRUCTS_PATH/cosmovisor/upgrades/${upgrade_name}/bin/structsd"
  if [ ! -x "$bin" ]; then
    echo "FATAL: missing upgrade binary for ${upgrade_name} at $bin" >&2
    exit 1
  fi
done

# Earlier images registered every plan with `cosmovisor add-batch-upgrade`.
# Its watcher writes the next plan into data/upgrade-info.json long before that
# plan's height, so remove the batch state from existing volumes. Upgrades are
# driven by x/upgrade halting the old binary and the reconciler below.
rm -f "$BATCH_FILE"
for upgrade_name in "${KNOWN_UPGRADES[@]}"; do
  rm -f "$STRUCTS_PATH/data/upgrade-info.json.${upgrade_name}"
done

# Point cosmovisor/current at the binary for the next block, from the height
# committed in data/application.db.
bash /root/scripts/reconcile-cosmovisor-current.sh

# Always verify the committed plan before swapping. Run any operator hook
# after that check, with the same working directory and arguments.
if [ -n "${COSMOVISOR_CUSTOM_PREUPGRADE:-}" ] && [ "$COSMOVISOR_CUSTOM_PREUPGRADE" != check-upgrade-plan.sh ]; then
  export STRUCTS_OPERATOR_PREUPGRADE="$COSMOVISOR_CUSTOM_PREUPGRADE"
fi
export COSMOVISOR_CUSTOM_PREUPGRADE=check-upgrade-plan.sh
install -m 0755 /root/scripts/check-upgrade-plan.sh "$DAEMON_HOME/cosmovisor/check-upgrade-plan.sh"

# Point utility scripts at the active binary (fallback to genesis pre-upgrade).
if [ -L "$CURRENT_LINK" ] && [ -x "$CURRENT_LINK/bin/structsd" ]; then
  ln -sf "$CURRENT_LINK/bin/structsd" /usr/bin/structsd
else
  ln -sf "$GENESIS_DST_DIR/structsd" /usr/bin/structsd
fi

export DAEMON_NAME DAEMON_HOME DAEMON_ALLOW_DOWNLOAD_BINARIES
export DAEMON_RESTART_AFTER_UPGRADE UNSAFE_SKIP_BACKUP

# A synced daemon can halt consensus yet keep its process alive. If the
# supervisor cannot read RPC height, request a restart only for a stuck
# handoff. The entrypoint rechecks the committed database before switching.
if [ "$(readlink "$CURRENT_LINK")" != "upgrades/${GOVERNED_UPGRADE%%:*}" ]; then
  structs-chain-height --home "$STRUCTS_PATH" --watch-upgrade "$GOVERNED_UPGRADE" --watch-parent "$$" &
fi

echo "Launching cosmovisor (DAEMON_NAME=$DAEMON_NAME DAEMON_HOME=$DAEMON_HOME)"
# exec so cosmovisor is PID 1 and signals from `docker stop` reach the daemon.
# Cosmovisor normally swaps at the upgrade in-process. If it exits, the
# container restart policy brings it back and the reconciler selects the
# binary for the next committed-state boundary.
exec cosmovisor run start --home "$STRUCTS_PATH" ${STRUCTSD_ARGUMENTS}
