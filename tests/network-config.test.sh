#!/usr/bin/env bash
# Offline volume initialization and restart tests. Only the temporary home
# receives a genesis or docker-specific configuration.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/tools" "$WORK/fixture"
export PATH="$WORK/tools:$PATH" FIXTURE="$WORK/fixture" CLONED="$WORK/cloned"
export STRUCTS_CHAIN_ID=structstestnet-111 STRUCTS_NETWORK_VERSION=117b
export STRUCTS_MIN_GAS_PRICES=0ualpha
cat > "$WORK/tools/git" <<'EOF'
#!/usr/bin/env bash
set -eu
touch "$CLONED"
[ "$1" = clone ] && [ "$4" = --branch ] && [ "$5" = "$STRUCTS_NETWORK_VERSION" ] || exit 2
if [ "${CLONE_FAIL:-0}" = 1 ]; then exit 1; fi
cp -R "$FIXTURE" "$7"
EOF
chmod +x "$WORK/tools/git"

# The Ubuntu image uses GNU sed. BSD sed requires an explicit empty suffix.
if [[ "$OSTYPE" = darwin* ]]; then
  cat > "$WORK/tools/sed" <<'EOF'
#!/usr/bin/env bash
exec /usr/bin/sed -i '' "${@:2}"
EOF
  chmod +x "$WORK/tools/sed"
fi

configure() {
  bash "$REPO/scripts/network-config.sh" > "$WORK/output" 2>&1
}

refuse() {
  local label="$1"
  cp -R "$STRUCTS_PATH" "$WORK/before"
  rm -f "$CLONED"
  if configure; then
    echo "FAIL: $label allowed" >&2
    exit 1
  fi
  diff -r "$WORK/before" "$STRUCTS_PATH"
  rm -rf "$WORK/before"
  if [ "${2:-}" = download ]; then
    [ -f "$CLONED" ]
  else
    [ ! -e "$CLONED" ]
  fi
  echo "PASS: $label refused with the original home intact"
}

printf '{"chain_id":"%s"}\n' "$STRUCTS_CHAIN_ID" > "$FIXTURE/genesis.json"
printf '{"addrs":[]}\n' > "$FIXTURE/addrbook.json"
for layout in empty image; do
  export STRUCTS_PATH="$WORK/$layout"
  if [ "$layout" = image ]; then
    mkdir -p "$STRUCTS_PATH/config" "$STRUCTS_PATH/data"
    cp "$REPO/config/default/"*.toml "$STRUCTS_PATH/config/"
    printf '[rpc]\nladdr = "tcp://127.0.0.1:26657"\n' > "$STRUCTS_PATH/config/config.toml"
  fi
  configure || { cat "$WORK/output" >&2; exit 1; }
  [ "$(cat "$STRUCTS_PATH/status/network")" = "$STRUCTS_CHAIN_ID" ]
  cmp "$FIXTURE/genesis.json" "$STRUCTS_PATH/config/genesis.json"
  cmp "$FIXTURE/addrbook.json" "$STRUCTS_PATH/config/addrbook.json"
  grep -Fxq "chain-id = \"$STRUCTS_CHAIN_ID\"" "$STRUCTS_PATH/config/client.toml"
  echo "PASS: $layout volume initialized"
done

# Existing v0.23 state, including a changed local peer list, survives startup.
mkdir -p "$STRUCTS_PATH/data/application.db"
printf 'committed state' > "$STRUCTS_PATH/data/application.db/000001.log"
printf 'signing state' > "$STRUCTS_PATH/data/priv_validator_state.json"
printf 'local peers' > "$STRUCTS_PATH/config/addrbook.json"
rm -f "$CLONED"
STRUCTS_NETWORK_VERSION=116b configure
[ ! -e "$CLONED" ]
grep -Fxq 'committed state' "$STRUCTS_PATH/data/application.db/000001.log"
grep -Fxq 'signing state' "$STRUCTS_PATH/data/priv_validator_state.json"
grep -Fxq 'local peers' "$STRUCTS_PATH/config/addrbook.json"
echo 'PASS: matching chain restarts offline without replacing state'

# The guard must run before the template overlay and any TOML edits.
rm "$STRUCTS_PATH/status/docker-config-v1"
echo '# custom settings' >> "$STRUCTS_PATH/config/app.toml"
STRUCTS_CHAIN_ID=another-network refuse 'different configured chain'
STRUCTS_CHAIN_ID='' refuse 'empty configured chain'
: > "$STRUCTS_PATH/status/network"
refuse 'empty network marker'
rm "$STRUCTS_PATH/status/network"
refuse 'missing network marker with matching genesis'

for entry in data/application.db/000002.log data/priv_validator_state.json \
             data/snapshots/1/chunk config/priv_validator_key.json .restored; do
  export STRUCTS_PATH="$WORK/partial-$entry"
  mkdir -p "$STRUCTS_PATH/$(dirname "$entry")"
  printf 'preserve' > "$STRUCTS_PATH/$entry"
  refuse "partial restore with $entry"
done

export STRUCTS_PATH="$WORK/retry"
mkdir -p "$STRUCTS_PATH/data"
CLONE_FAIL=1 refuse 'clone failure' download
printf '{"chain_id":"unexpected"}\n' > "$FIXTURE/genesis.json"
refuse 'wrong genesis' download
printf '{"chain_id":"%s"}\n' "$STRUCTS_CHAIN_ID" > "$FIXTURE/genesis.json"
: > "$FIXTURE/addrbook.json"
refuse 'incomplete address book' download
printf '{"addrs":[]}\n' > "$FIXTURE/addrbook.json"
configure
[ "$(cat "$STRUCTS_PATH/status/network")" = "$STRUCTS_CHAIN_ID" ]
echo 'PASS: valid download works on retry'
