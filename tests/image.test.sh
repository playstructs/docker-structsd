#!/usr/bin/env bash
# Run inside the candidate image with --network none and no node volumes.
# start.sh stages real image binaries; a cosmovisor shim verifies selection
# without starting a second node or submitting transactions.
set -euo pipefail
test -x /opt/structs/cosmovisor/upgrades/v0.22.0/bin/structsd
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/tools"
cat > "$WORK/tools/height" <<'EOF'
#!/usr/bin/env bash
if [ "$TEST_HEIGHT" = fail ]; then exit 1; fi
printf '%s\n' "$TEST_HEIGHT"
EOF
cat > "$WORK/tools/cosmovisor" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[ "$1 $2 $3 $4" = "run start --home $STRUCTS_PATH" ]
[ "$DAEMON_HOME" = "$STRUCTS_PATH" ]
[ "$DAEMON_ALLOW_DOWNLOAD_BINARIES" = false ]
[ "$(readlink "$STRUCTS_PATH/cosmovisor/current")" = "$TEST_EXPECTED" ]
[ ! -f "$STRUCTS_PATH/data/upgrade-info.json.batch" ]
source /root/scripts/upgrades.conf.sh
cmp /opt/structs/cosmovisor/genesis/bin/structsd "$STRUCTS_PATH/cosmovisor/genesis/bin/structsd"
for entry in "${UPGRADES[@]}"; do
  cmp "/opt/structs/cosmovisor/upgrades/${entry%%:*}/bin/structsd" "$STRUCTS_PATH/cosmovisor/upgrades/${entry%%:*}/bin/structsd"
done
[ "$(/usr/bin/structsd version)" = "$TEST_VERSION" ]
touch "$STRUCTS_PATH/launched"
EOF
chmod +x "$WORK/tools/height" "$WORK/tools/cosmovisor"
export PATH="$WORK/tools:$PATH" STRUCTS_CHAIN_HEIGHT_CMD="$WORK/tools/height"
export STRUCTSD_ARGUMENTS='--log_level info --minimum-gas-prices 0ualpha'
export STRUCTS_CHAIN_ID=structstestnet-111 DAEMON_ALLOW_DOWNLOAD_BINARIES=false

for height in 3352998 3352999 3353000 fail; do
  export STRUCTS_PATH="$WORK/home-$height" DAEMON_HOME="$WORK/home-$height" TEST_HEIGHT="$height"
  export TEST_EXPECTED=upgrades/v0.22.0 TEST_VERSION=0.22.0
  if [ "$height" = 3352998 ]; then
    export TEST_EXPECTED=upgrades/v0.21.0 TEST_VERSION=0.21.0
  fi
  mkdir -p "$STRUCTS_PATH/status" "$STRUCTS_PATH/data" "$STRUCTS_PATH/cosmovisor"
  printf '%s' "$STRUCTS_CHAIN_ID" > "$STRUCTS_PATH/status/network"
  printf '{"name":"v0.22.0","height":3353000}' > "$STRUCTS_PATH/data/upgrade-info.json.batch"
  ln -s upgrades/v0.21.0 "$STRUCTS_PATH/cosmovisor/current"
  if [ "$height" = fail ]; then
    if bash /root/scripts/start.sh; then echo 'FAIL: unreadable height launched node' >&2; exit 1; fi
    [ ! -e "$STRUCTS_PATH/launched" ]
    [ "$(readlink "$STRUCTS_PATH/cosmovisor/current")" = upgrades/v0.21.0 ]
  else
    bash /root/scripts/start.sh
    [ -f "$STRUCTS_PATH/launched" ]
    rm "$STRUCTS_PATH/launched"
    bash /root/scripts/start.sh
    [ -f "$STRUCTS_PATH/launched" ]
  fi
  echo "PASS: image start at committed height $height"
done
