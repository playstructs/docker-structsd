#!/usr/bin/env bash
# Configure chain data and docker-specific node settings (idempotent).
set -euo pipefail

: "${STRUCTS_PATH:=/root/.structs}"
: "${STRUCTS_CHAIN_ID:?Set STRUCTS_CHAIN_ID before configuring the node}"
: "${STRUCTS_MIN_GAS_PRICES:=0ualpha}"
: "${STRUCTS_API_ADDRESS:=tcp://0.0.0.0:1317}"

DEFAULTS_DIR="$(dirname "$0")/../config/default"
CONFIG_DIR="$STRUCTS_PATH/config"
DOCKER_CONFIG_MARKER="$STRUCTS_PATH/status/docker-config-v1"
NETWORK_MARKER="$STRUCTS_PATH/status/network"

apply_docker_config() {
  if [ -d "$DEFAULTS_DIR" ]; then
    mkdir -p "$CONFIG_DIR"
    if [ ! -f "$CONFIG_DIR/app.toml" ] || [ ! -f "$DOCKER_CONFIG_MARKER" ]; then
      if [ -f "$CONFIG_DIR/app.toml" ]; then
        echo "Replacing structsd-init app.toml with docker template"
      else
        echo "Seeding config from image defaults"
      fi
      cp -f "$DEFAULTS_DIR/app.toml" "$CONFIG_DIR/app.toml"
      if [ ! -f "$CONFIG_DIR/client.toml" ]; then
        cp -f "$DEFAULTS_DIR/client.toml" "$CONFIG_DIR/client.toml"
      fi
    fi
  else
    echo "No $DEFAULTS_DIR; skipping app.toml template overlay"
  fi

  if [ -f "$CONFIG_DIR/app.toml" ]; then
    sed -i 's/^minimum-gas-prices = .*/minimum-gas-prices = "'"${STRUCTS_MIN_GAS_PRICES}"'"/' \
      "$CONFIG_DIR/app.toml"
    sed -i '/^\[api\]/,/^\[/ s|^address = .*|address = "'"${STRUCTS_API_ADDRESS}"'"|' \
      "$CONFIG_DIR/app.toml"
    sed -i '/^\[api\]/,/^\[/ s/^enable = .*/enable = true/' "$CONFIG_DIR/app.toml"
  fi

  if [ -f "$CONFIG_DIR/config.toml" ]; then
    sed -i '/^\[rpc\]/,/^\[/ s|^laddr = "tcp://127.0.0.1:26657"|laddr = "tcp://0.0.0.0:26657"|' \
      "$CONFIG_DIR/config.toml"
  fi

  touch "$DOCKER_CONFIG_MARKER"
}

echo "Checking Chain Configuration"
if [ -f "$NETWORK_MARKER" ]; then
  previous_chain="$(cat "$NETWORK_MARKER")"
  if [ "$previous_chain" != "$STRUCTS_CHAIN_ID" ]; then
    echo "FATAL: $NETWORK_MARKER identifies '${previous_chain}' but STRUCTS_CHAIN_ID is '${STRUCTS_CHAIN_ID}'. Check the selected volume or use a fresh one." >&2
    exit 1
  fi
  apply_docker_config
else
  # A new Docker volume can inherit the image's TOML templates and empty
  # directories. Refuse anything else before writing even the config files.
  # A restored snapshot can contain database or signing state without a marker.
  if [ -d "$STRUCTS_PATH" ]; then
    existing="$(cd "$STRUCTS_PATH" && find . -mindepth 1 \
      ! \( -type d \( -path ./config -o -path ./data -o -path ./status \) \) \
      ! \( -type f \( -path ./config/client.toml -o -path ./config/app.toml -o -path ./config/config.toml \) \) \
      -print -quit)"
    if [ -n "$existing" ]; then
      echo "FATAL: missing $NETWORK_MARKER on a populated node home. Verify the chain and restore its marker or use a fresh volume." >&2
      exit 1
    fi
  fi

  # Validate the download outside the home so a failed clone can be retried.
  : "${STRUCTS_NETWORK_VERSION:?Set STRUCTS_NETWORK_VERSION to initialize a fresh volume}"
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT
  echo "Cloning network details from branch ${STRUCTS_NETWORK_VERSION}"
  git clone --depth 1 --branch "$STRUCTS_NETWORK_VERSION" https://github.com/playstructs/structs-networks.git "$work/network"
  if ! jq -e --arg chain "$STRUCTS_CHAIN_ID" '.chain_id == $chain' "$work/network/genesis.json" >/dev/null \
      || [ ! -s "$work/network/addrbook.json" ]; then
    echo "FATAL: network branch must supply a genesis for $STRUCTS_CHAIN_ID and an address book" >&2
    exit 1
  fi

  mkdir -p "$STRUCTS_PATH/status"
  apply_docker_config
  cp "$work/network/genesis.json" "$work/network/addrbook.json" "$CONFIG_DIR/"
  sed -i 's/^chain-id = .*/chain-id = "'"$STRUCTS_CHAIN_ID"'"/' "$CONFIG_DIR/client.toml"
  printf '%s\n' "$STRUCTS_CHAIN_ID" > "$NETWORK_MARKER"
fi

echo "Network Configuration Process Completed Successfully"
exit 0
