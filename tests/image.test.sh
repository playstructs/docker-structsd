#!/usr/bin/env bash
# Run inside the candidate image with --network none and no node volumes.
# start.sh stages real image binaries; a cosmovisor shim verifies selection
# without starting a second node or submitting transactions.
set -euo pipefail
sha256sum -c - <<'EOF'
1358fce91436991f5e0e37f319c2a9789f84b943ab9d8a5c676795b5c0c3b53c  /opt/structs/cosmovisor/upgrades/v0.23.0/bin/structsd
f5e8e169f10cd048f22726af6a67d330b6401e21b7917398be0091d7a8faa7d8  /opt/structs/cosmovisor/upgrades/v0.24.0/bin/structsd
EOF
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/tools"
cat > "$WORK/tools/height" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = --plan-file ]; then exec structs-chain-height "$@"; fi
if [ "$TEST_HEIGHT" = fail ]; then exit 1; fi
case "$TEST_HEIGHT" in
  4795999) echo "$TEST_HEIGHT scheduled" ;;
  4796000) echo "$TEST_HEIGHT applied" ;;
  *) echo "$TEST_HEIGHT before" ;;
esac
EOF
cat > "$WORK/tools/cosmovisor" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[ "$1 $2 $3 $4" = "run start --home $STRUCTS_PATH" ]
[ "$DAEMON_HOME" = "$STRUCTS_PATH" ]
[ "$DAEMON_ALLOW_DOWNLOAD_BINARIES" = false ]
[ "$DAEMON_RESTART_AFTER_UPGRADE" = true ]
[ "$COSMOVISOR_CUSTOM_PREUPGRADE" = check-upgrade-plan.sh ]
[ -x "$DAEMON_HOME/cosmovisor/check-upgrade-plan.sh" ]
cmp /root/scripts/check-upgrade-plan.sh "$DAEMON_HOME/cosmovisor/check-upgrade-plan.sh"
[ "$(readlink "$STRUCTS_PATH/cosmovisor/current")" = "$TEST_EXPECTED" ]
[ ! -f "$STRUCTS_PATH/data/upgrade-info.json.batch" ]
[ ! -f "$STRUCTS_PATH/data/upgrade-info.json.v0.24.0" ]
source /root/scripts/upgrades.conf.sh
cmp /opt/structs/cosmovisor/genesis/bin/structsd "$STRUCTS_PATH/cosmovisor/genesis/bin/structsd"
for entry in "${UPGRADES[@]}"; do
  cmp "/opt/structs/cosmovisor/upgrades/${entry%%:*}/bin/structsd" "$STRUCTS_PATH/cosmovisor/upgrades/${entry%%:*}/bin/structsd"
done
[ "$(/usr/bin/structsd version)" = "$TEST_VERSION" ]
[ "$(structsd version)" = "$TEST_VERSION" ]
touch "$STRUCTS_PATH/launched"
EOF
chmod +x "$WORK/tools/height" "$WORK/tools/cosmovisor"
export PATH="$WORK/tools:$PATH" STRUCTS_CHAIN_HEIGHT_CMD="$WORK/tools/height"
export STRUCTSD_ARGUMENTS='--log_level info --minimum-gas-prices 0ualpha'
export STRUCTS_CHAIN_ID=structstestnet-111

# Reuse one volume through the boundary, including a restart at H-1.
export STRUCTS_PATH="$WORK/home" DAEMON_HOME="$WORK/home"
mkdir -p "$STRUCTS_PATH/status" "$STRUCTS_PATH/data" "$STRUCTS_PATH/cosmovisor"
printf '%s' "$STRUCTS_CHAIN_ID" > "$STRUCTS_PATH/status/network"
printf '{"name":"v0.24.0","height":4796000}' > "$STRUCTS_PATH/data/upgrade-info.json.batch"
touch "$STRUCTS_PATH/data/upgrade-info.json.v0.24.0"
ln -s upgrades/v0.23.0 "$STRUCTS_PATH/cosmovisor/current"
staged="$STRUCTS_PATH/cosmovisor/upgrades/v0.24.0/bin/structsd"
for height in fail 4795998 4795999 4795999 4796000; do
  export TEST_HEIGHT="$height" TEST_EXPECTED=upgrades/v0.24.0 TEST_VERSION=0.24.0
  if [ "$height" = 4795998 ]; then
    export TEST_EXPECTED=upgrades/v0.23.0 TEST_VERSION=0.23.0
  fi
  if [ "$height" = fail ]; then
    if bash /root/scripts/start.sh > "$WORK/start.log" 2>&1; then
      echo 'FAIL: unreadable height launched node' >&2; exit 1
    fi
    grep -F 'could not read committed chain height' "$WORK/start.log"
    [ ! -e "$STRUCTS_PATH/launched" ]
    [ "$(readlink "$STRUCTS_PATH/cosmovisor/current")" = upgrades/v0.23.0 ]
    # An executable with the correct size but different contents must be repaired.
    printf 'X' | dd of="$staged" conv=notrunc status=none
  else
    bash /root/scripts/start.sh
    [ -f "$STRUCTS_PATH/launched" ]
    rm "$STRUCTS_PATH/launched"
    if [ "$height" = 4795998 ]; then
      unchanged="$(stat -c '%i:%y' "$staged")"
    else
      [ "$(stat -c '%i:%y' "$staged")" = "$unchanged" ]
    fi
  fi
  echo "PASS: image start at committed height $height"
done
