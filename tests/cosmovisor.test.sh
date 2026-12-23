#!/usr/bin/env bash
# Actual packaged Cosmovisor, simulated app halt, isolated home and no network.
# This proves supervisor handoff, not application migration or consensus state.
set -euo pipefail
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export DAEMON_NAME=structsd DAEMON_RESTART_AFTER_UPGRADE=true
export DAEMON_ALLOW_DOWNLOAD_BINARIES=false UNSAFE_SKIP_BACKUP=true
export COSMOVISOR_CUSTOM_PREUPGRADE=check-upgrade-plan.sh

check_handoff() {
  local previous="$1" previous_height="$2" plan="$3" height="$4" rpc_height="$5"
  local expected="${6:-allow}"
  export DAEMON_HOME="$WORK/$plan-$rpc_height-$expected" TEST_RPC_HEIGHT="$rpc_height"
  export TEST_PLAN="$plan" TEST_HEIGHT="$height"
  local upgrades="$DAEMON_HOME/cosmovisor/upgrades"
  mkdir -p "$DAEMON_HOME/data" "$upgrades/$previous/bin" "$upgrades/$plan/bin"
  export STRUCTS_CHAIN_HEIGHT_CMD="$DAEMON_HOME/height"
  local status=before
  if [ "$height" = 4796000 ]; then status=scheduled; fi
  if [ "$expected" = inactive ]; then status=inactive; fi
  printf '#!/usr/bin/env bash\nif [ "$1" = --plan-file ]; then exec structs-chain-height "$@"; fi\necho "%s %s"\n' "$((height - 1))" "$status" > "$DAEMON_HOME/height"
  chmod +x "$DAEMON_HOME/height"
  install -m 0755 /root/scripts/check-upgrade-plan.sh "$DAEMON_HOME/cosmovisor/check-upgrade-plan.sh"
  ln -s "upgrades/$previous" "$DAEMON_HOME/cosmovisor/current"
  printf '{"name":"%s","height":%s}' "$previous" "$previous_height" > "$upgrades/$previous/upgrade-info.json"
  cat > "$upgrades/$previous/bin/structsd" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "$1" = status ]; then
  touch "$DAEMON_HOME/status-queried"
  if [ "$TEST_RPC_HEIGHT" = fail ]; then exit 1; fi
  printf '{"sync_info":{"latest_block_height":"%s"}}' "$TEST_RPC_HEIGHT"
  exit 0
fi
[ "$1" = start ]
printf '{"name":"%s","height":%s}' "$TEST_PLAN" "$TEST_HEIGHT" > "$DAEMON_HOME/data/upgrade-info.json"
exit 1
EOF
  cat > "$upgrades/$plan/bin/structsd" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "$1" = pre-upgrade ]; then exit 1; fi
[ "$1" = start ]
touch "$DAEMON_HOME/upgrade-started"
EOF
  chmod +x "$upgrades"/*/bin/structsd
  if [ "$expected" != allow ] || [ "$rpc_height" != "$height" ]; then
    if timeout 30s /usr/local/bin/cosmovisor run start; then
      echo 'FAIL: expected supervisor exit before switching binaries' >&2; exit 1
    elif [ "$?" = 124 ]; then
      echo 'FAIL: supervisor timed out' >&2; exit 1
    fi
    [ ! -f "$DAEMON_HOME/upgrade-started" ]
    [ "$(jq -r .name "$DAEMON_HOME/data/upgrade-info.json")" = "$plan" ]
    if [ "$expected" != allow ]; then
      [ -f "$DAEMON_HOME/status-queried" ]
      [ "$(readlink -f "$DAEMON_HOME/cosmovisor/current")" = "$upgrades/$previous" ]
      echo "PASS: packaged Cosmovisor refused $plan at $height ($expected)"
      return
    fi
    # v1.7.0 checks RPC height before swapping. At H-1 or with the old
    # process already gone, it exits instead. Startup recovery must work.
    STRUCTS_PATH="$DAEMON_HOME" STRUCTS_CHAIN_HEIGHT_CMD="$DAEMON_HOME/height" \
      bash /root/scripts/reconcile-cosmovisor-current.sh
  fi
  timeout 30s /usr/local/bin/cosmovisor run start
  [ -f "$DAEMON_HOME/upgrade-started" ]
  [ "$(readlink -f "$DAEMON_HOME/cosmovisor/current")" = "$upgrades/$plan" ]
  [ "$(jq -r .height "$DAEMON_HOME/cosmovisor/current/upgrade-info.json")" = "$height" ]
  echo "PASS: packaged Cosmovisor $plan upgrade with RPC height $rpc_height"
}

check_handoff v0.22.0 3353000 v0.23.0 3621500 3621500
check_handoff v0.22.0 3353000 v0.23.0 3621500 3621499
check_handoff v0.22.0 3353000 v0.23.0 3621500 fail
check_handoff v0.23.0 3621500 v0.24.0 4796000 4796000
check_handoff v0.23.0 3621500 v0.24.0 4796000 4795999
check_handoff v0.23.0 3621500 v0.24.0 4796000 fail
check_handoff v0.23.0 3621500 v0.24.0 4763000 4763000 reject
check_handoff v0.23.0 3621500 v0.24.0 4796000 4796000 inactive
