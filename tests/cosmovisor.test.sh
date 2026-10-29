#!/usr/bin/env bash
# Actual packaged Cosmovisor, simulated app halt, isolated home and no network.
# This proves supervisor handoff, not application migration or consensus state.
set -euo pipefail
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export DAEMON_HOME="$WORK" DAEMON_NAME=structsd DAEMON_RESTART_AFTER_UPGRADE=true
export DAEMON_ALLOW_DOWNLOAD_BINARIES=false UNSAFE_SKIP_BACKUP=true
for rpc_height in 3353000 3352999 fail; do
export DAEMON_HOME="$WORK/$rpc_height" TEST_RPC_HEIGHT="$rpc_height"
mkdir -p "$DAEMON_HOME/data" "$DAEMON_HOME/cosmovisor/upgrades/v0.21.0/bin" "$DAEMON_HOME/cosmovisor/upgrades/v0.22.0/bin"
ln -s upgrades/v0.21.0 "$DAEMON_HOME/cosmovisor/current"
printf '{"name":"v0.21.0","height":2283000}' > "$DAEMON_HOME/cosmovisor/upgrades/v0.21.0/upgrade-info.json"
cat > "$DAEMON_HOME/cosmovisor/upgrades/v0.21.0/bin/structsd" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "$1" = status ]; then
  if [ "$TEST_RPC_HEIGHT" = fail ]; then exit 1; fi
  printf '{"sync_info":{"latest_block_height":"%s"}}' "$TEST_RPC_HEIGHT"
  exit 0
fi
[ "$1" = start ]
printf '{"name":"v0.22.0","height":3353000}' > "$DAEMON_HOME/data/upgrade-info.json"
exit 1
EOF
cat > "$DAEMON_HOME/cosmovisor/upgrades/v0.22.0/bin/structsd" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "$1" = pre-upgrade ]; then exit 1; fi
[ "$1" = start ]
touch "$DAEMON_HOME/v022-started"
EOF
chmod +x "$DAEMON_HOME"/cosmovisor/upgrades/*/bin/structsd
if [ "$rpc_height" = 3353000 ]; then
  timeout 30s /usr/local/bin/cosmovisor run start
else
  # v1.7.0 checks RPC height before swapping. At H-1 or with the old
  # process already gone, it exits instead. Startup recovery must work.
  if timeout 30s /usr/local/bin/cosmovisor run start; then
    echo 'FAIL: expected supervisor exit when RPC cannot prove H' >&2; exit 1
  fi
  [ ! -f "$DAEMON_HOME/v022-started" ]
  printf '#!/usr/bin/env bash\nprintf "3352999\\n"\n' > "$DAEMON_HOME/height"
  chmod +x "$DAEMON_HOME/height"
  STRUCTS_PATH="$DAEMON_HOME" STRUCTS_CHAIN_HEIGHT_CMD="$DAEMON_HOME/height" \
    bash /root/scripts/reconcile-cosmovisor-current.sh
  timeout 30s /usr/local/bin/cosmovisor run start
fi
[ -f "$DAEMON_HOME/v022-started" ]
[ "$(readlink -f "$DAEMON_HOME/cosmovisor/current")" = "$DAEMON_HOME/cosmovisor/upgrades/v0.22.0" ]
[ "$(jq -r .height "$DAEMON_HOME/cosmovisor/current/upgrade-info.json")" = 3353000 ]
echo "PASS: packaged Cosmovisor upgrade with RPC height $rpc_height"
done
