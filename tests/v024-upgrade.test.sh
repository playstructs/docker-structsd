#!/usr/bin/env bash
# Run with docker run --network none --rm --entrypoint bash. Pass
# --restart-at-h-1 to interrupt v0.23 before it writes the new upgrade plan.
# All keys, chain data and logs are private to a fresh temporary directory.
set -Eeuo pipefail
umask 077
mode=${1:-normal}
case "$mode" in
  normal|--restart-at-h-1|--unreachable-status|--no-plan) ;;
  *) echo "Usage: $0 [--restart-at-h-1|--unreachable-status|--no-plan]" >&2; exit 2 ;;
esac

WORK="$(mktemp -d)"
source "$(dirname "$0")/v024-common.sh"

start_image() {
  log="$WORK/$1.log"
  bash /root/scripts/start.sh >"$log" 2>&1 &
  pid=$!
}
check_version() {
  local version=$1 runtime
  [[ "$(readlink -f "$link")" == "$STRUCTS_PATH/cosmovisor/upgrades/v$version" ]]
  [[ "$(structsd version)" == "$version" ]]
  runtime=$(curl -fsS --max-time 6 http://127.0.0.1:1317/cosmos/base/tendermint/v1beta1/node_info | jq -er '.application_version.version')
  [[ "${runtime#v}" == "$version" ]]
  bash /root/scripts/health-check-sync-state.sh
  echo "PASS: CLI and node API both on $version at $(height), health check passed"
}

init_chain

# Seed a real v0.23 database near the boundary. The normal entrypoint would
# correctly select genesis on an empty volume.
log="$WORK/bootstrap.log"
"$old" start --home "$STRUCTS_PATH" $STRUCTSD_ARGUMENTS >"$log" 2>&1 &
pid=$!
wait_height $((init_h+3))
stop_node
committed=$(structs-chain-height --home "$STRUCTS_PATH")
echo "Initial committed height $committed"
(( committed >= init_h && committed < H-65 ))
printf '{"name":"v0.23.0","height":3621500,"time":"0001-01-01T00:00:00Z"}' > "$info"
if [[ "$mode" == --restart-at-h-1 || "$mode" == --no-plan ]]; then
  # The SDK checks halt-height before applying that block. CometBFT can
  # already report H while the application database is still at H-1.
  STRUCTSD_ARGUMENTS="$STRUCTSD_ARGUMENTS --halt-height $H" start_image before
else
  start_image before
fi
wait_height $((committed+3))
check_version 0.23.0
if [[ "$mode" == --no-plan ]]; then
  # Deliberately skip the vote. Even a correctly named plan file at H-1
  # must not authorize this upgrade, and neither may the height alone.
  for i in {1..240}; do
    if grep -q "halt per configuration height $H" "$log"; then break; fi
    sleep .5
  done
  stop_node
  [[ "$(structs-chain-height --home "$STRUCTS_PATH")" == $((H-1)) ]]
  printf '{"name":"v0.24.0","height":4796000}' > "$info"
  start_image absent
  wait_height $((H+3))
  check_version 0.23.0
  stop_node
  committed=$(structs-chain-height --home "$STRUCTS_PATH")
  # Simulate a power loss during an in-place metadata write.
  printf '{"name":"v0.24.0","height":47' > "$info"
  cp "$info" "$WORK/partial"
  start_image partial
  wait_height $((committed+3))
  cmp "$WORK/partial" "$info".invalid-at-"$committed".*
  check_version 0.23.0
  echo "PASS: no activation without governance, malformed metadata preserved"
  exit 0
fi
schedule_upgrade
if [[ "$mode" == --unreachable-status ]]; then
  # Break only the CLI's default status endpoint. Keep the actual RPC
  # online and use it explicitly to verify the switch before restoring.
  cp "$STRUCTS_PATH/config/client.toml" "$WORK/client.good"
  sed -i 's|^node = .*|node = "tcp://127.0.0.1:26789"|' "$STRUCTS_PATH/config/client.toml"
  if structsd status --home "$STRUCTS_PATH" >/dev/null 2>&1; then
    echo "Expected the status endpoint to be unreachable" >&2
    exit 1
  fi
fi
deadline=$((SECONDS+170))
restarts=0
finished=no
while (( SECONDS < deadline )); do
  if [[ "$mode" == --restart-at-h-1 ]] && (( restarts == 0 )) && grep -q "halt per configuration height $H" "$log"; then
    # A configured halt stops consensus but leaves the RPC process running.
    stop_node
  fi
  if [[ -z "$pid" ]] || ! kill -0 "$pid" 2>/dev/null; then
    if [[ -n "$pid" ]]; then wait "$pid" || :; pid=; fi
    [[ "$restarts" == 0 ]]
    if [[ "$mode" == --restart-at-h-1 ]]; then
      jq -e '.name=="v0.23.0" and (.height|tonumber)==3621500' "$info" >/dev/null
    else
      jq -e --argjson h "$H" '.name=="v0.24.0" and (.height|tonumber)==$h' "$info" >/dev/null
    fi
    committed=$(structs-chain-height --home "$STRUCTS_PATH")
    [[ "$committed" == $((H-1)) ]]
    echo "Restarting the entrypoint at committed height $committed"
    restarts=1
    start_image after
  elif h=$(height); then
    if (( h >= H+3 )); then finished=yes; break; fi
  fi
  sleep .3
done
[[ "$finished" == yes ]]
if [[ "$mode" == --restart-at-h-1 ]]; then
  [[ "$restarts" == 1 && -f "$info.stale-v0.23.0-at-$((H-1))" ]]
elif [[ "$mode" == --unreachable-status ]]; then
  [[ "$restarts" == 1 ]]
  grep -F "still pending after 30s" "$WORK/before.log"
  applied
  cp "$WORK/client.good" "$STRUCTS_PATH/config/client.toml"
  echo "PASS: stalled supervisor exited and recovered before status was restored"
fi
check_version 0.24.0
applied
echo "PASS: upgrade applied exactly at $H, fallback restarts $restarts"
for h in $((H-1)) "$H" $((H+1)); do
  rpc_get "block?height=$h" | jq -er --arg chain "$STRUCTS_CHAIN_ID" --argjson h "$h" '
    .result.block.header |
    select(.chain_id==$chain and (.height|tonumber)==$h and (.app_hash|length)>0) |
    "Validated block \(.height) with app hash \(.app_hash)"'
done
stop_node
committed=$(structs-chain-height --home "$STRUCTS_PATH")
start_image restart
wait_height $((committed+3))
check_version 0.24.0
applied
stop_node
echo "PASS: repeated start at $committed retained v0.24.0 and continued committing to $(structs-chain-height --home "$STRUCTS_PATH")"
