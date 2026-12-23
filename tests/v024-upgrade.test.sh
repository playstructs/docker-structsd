#!/usr/bin/env bash
# Run with docker run --network none --rm --entrypoint bash. Pass
# --restart-at-h-1 to interrupt v0.23 before it writes the new upgrade plan.
# All keys, chain data and logs are private to a fresh temporary directory.
set -Eeuo pipefail
umask 077
case "${1:-}" in
  '') restart_before=false ;;
  --restart-at-h-1) restart_before=true ;;
  *) echo "Usage: $0 [--restart-at-h-1]" >&2; exit 2 ;;
esac
[[ -f /.dockerenv && -z "$(tail -n +2 /proc/net/route)" ]] || { echo 'Requires isolated Docker networking' >&2; exit 2; }
# Docker Desktop may include disabled tunnel devices.
for interface in /sys/class/net/*/flags; do
  if [[ "$interface" != /sys/class/net/lo/flags ]] && (( $(cat "$interface") & 1 )); then
    echo "Non-loopback interface is up" >&2
    exit 2
  fi
done

WORK="$(mktemp -d)"
export HOME="$WORK"
export STRUCTS_PATH="$WORK/.structs" DAEMON_HOME="$WORK/.structs" STRUCTS_CHAIN_ID="structs-local-v024-1"
export STRUCTSD_ARGUMENTS="--minimum-gas-prices 0ualpha --p2p.laddr tcp://127.0.0.1:26656 --p2p.pex=false
  --rpc.laddr tcp://127.0.0.1:26657 --api.enable=true --api.address tcp://127.0.0.1:1317
  --grpc.address 127.0.0.1:9090 --grpc-web.enable=false --pruning nothing"
export NO_PROXY='*' no_proxy='*'
old=/opt/structs/cosmovisor/upgrades/v0.23.0/bin/structsd
new=/opt/structs/cosmovisor/upgrades/v0.24.0/bin/structsd
rpc=http://127.0.0.1:26657
init_h=4795870
H=4796000
pid=
log="$WORK/init.log"
genesis="$STRUCTS_PATH/config/genesis.json"
link="$STRUCTS_PATH/cosmovisor/current"
info="$STRUCTS_PATH/data/upgrade-info.json"

stop_node() {
  local i
  if [[ -n "$pid" ]]; then
    kill -TERM "$pid" 2>/dev/null || :
    for i in {1..200}; do kill -0 "$pid" 2>/dev/null || break; sleep .1; done
    if kill -0 "$pid" 2>/dev/null; then echo "Node would not stop"; return 1; fi
    wait "$pid" || :
    pid=
  fi
}
cleanup() {
  local rc=$?
  if [[ "$rc" != 0 ]]; then
    echo "REHEARSAL FAILED, exit $rc, phase ${log##*/}" >&2
    if [[ -s "$log" ]]; then tail -n 35 "$log" | cut -c1-300 >&2; fi
  fi
  stop_node
}
trap cleanup EXIT
trap 'echo "Failure line $LINENO" >&2' ERR
rpc_get() { curl --max-time 2 -fsS "$rpc/$1" 2>/dev/null; }
height() {
  rpc_get status | jq -er --arg chain "$STRUCTS_CHAIN_ID" 'select(.result.node_info.network==$chain) | .result.sync_info.latest_block_height|tonumber'
}
wait_height() {
  local min=$1 deadline=$((SECONDS+110)) h
  while (( SECONDS < deadline )); do
    kill -0 "$pid" 2>/dev/null || { echo 'Node exited early' >&2; return 1; }
    if h=$(height) && (( h >= min )); then echo "Height $h reached"; return; fi
    sleep .4
  done
  echo "Timed out reaching $min" >&2
  return 1
}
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
submit() {
  local reply hash receipt deadline
  reply=$("$old" tx "$@" --home "$STRUCTS_PATH" --node tcp://127.0.0.1:26657 \
    --chain-id "$STRUCTS_CHAIN_ID" --from alice --keyring-backend test \
    --gas auto --gas-adjustment 1.5 --yes --output json)
  hash=$(jq -er 'select((.code//0|tonumber)==0) | .txhash | select(length==64)' <<< "$reply") || { jq '{code,raw_log}' <<<"$reply"; return 1; }
  deadline=$((SECONDS+15))
  while (( SECONDS < deadline )); do
    if receipt=$(rpc_get "tx?hash=0x$hash" | jq -ec '.result | select(.height!=null)'); then
      jq -e '(.tx_result.code//0|tonumber) == 0' <<<"$receipt" >/dev/null || { jq '.tx_result|{code,log}' <<<"$receipt"; return 1; }
      echo "Private $1 $2 confirmed at $(jq -r .height <<<"$receipt")"
      return
    fi
    sleep .2
  done
  echo 'No confirmed transaction receipt'; return 1
}
applied() {
  structsd query upgrade applied v0.24.0 --node tcp://127.0.0.1:26657 --home "$STRUCTS_PATH" --output json | jq -e --argjson h "$H" '(.height|tonumber)==$h' >/dev/null
}

echo 'Initializing a private chain with a single ephemeral validator'
[[ "$("$old" version)" == 0.23.0 && "$("$new" version)" == 0.24.0 ]]
"$old" init local --chain-id "$STRUCTS_CHAIN_ID" --home "$STRUCTS_PATH" >"$log" 2>&1
"$old" keys add alice --home "$STRUCTS_PATH" --keyring-backend test --no-backup >/dev/null 2>&1
"$old" genesis add-genesis-account alice 4000000000000000ualpha --keyring-backend test --home "$STRUCTS_PATH" >"$log" 2>&1
jq --argjson first "$init_h" '
  .initial_height=(if (.initial_height|type)=="string" then ($first|tostring) else $first end) |
  .app_state.staking.params.bond_denom="ualpha" |
  .app_state.gov.params += {
    voting_period:"14s", max_deposit_period:"120s", expedited_voting_period:"6s",
    min_deposit:[{denom:"ualpha",amount:"10000000"}],
    expedited_min_deposit:[{denom:"ualpha",amount:"50000000"}]
  } |
  if .app_state.crisis then .app_state.crisis.constant_fee.denom="ualpha" else . end |
  .app_state.slashing.params += {signed_blocks_window:"35000",min_signed_per_window:"0.05"}
' "$genesis" >"$genesis.new"
mv "$genesis.new" "$genesis"
"$old" genesis gentx alice 100000000ualpha --chain-id "$STRUCTS_CHAIN_ID" --keyring-backend test --ip 127.0.0.1 --home "$STRUCTS_PATH" >"$log" 2>&1
"$old" genesis collect-gentxs --home "$STRUCTS_PATH" >"$log" 2>&1
"$old" genesis validate --home "$STRUCTS_PATH" >"$log" 2>&1
sed -i 's/^timeout_commit = .*/timeout_commit = "250ms"/;s/^timeout_propose = .*/timeout_propose = "1s"/;s/^persistent_peers = .*/persistent_peers = ""/;s/^seeds = .*/seeds = ""/' "$STRUCTS_PATH/config/config.toml"
sed -i "s/^chain-id = .*/chain-id = \"$STRUCTS_CHAIN_ID\"/;s/^keyring-backend = .*/keyring-backend = \"test\"/" "$STRUCTS_PATH/config/client.toml"
mkdir -p "$STRUCTS_PATH/status"
printf '%s' "$STRUCTS_CHAIN_ID" > "$STRUCTS_PATH/status/network"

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
if "$restart_before"; then
  # The SDK checks halt-height before applying that block. CometBFT can
  # already report H while the application database is still at H-1.
  STRUCTSD_ARGUMENTS="$STRUCTSD_ARGUMENTS --halt-height $H" start_image before
else
  start_image before
fi
wait_height $((committed+3))
check_version 0.23.0
submit upgrade software-upgrade v0.24.0 --title 'Isolated upgrade' --summary 'Exercise a local release' --upgrade-height "$H" --upgrade-info '{}' --no-validate --deposit 10000000ualpha
submit gov vote 1 yes
scheduled=no
for i in {1..55}; do
  if curl -fsS --max-time 2 'http://127.0.0.1:1317/cosmos/upgrade/v1beta1/current_plan' 2>/dev/null | jq -e --argjson h "$H" '.plan.name=="v0.24.0" and (.plan.height|tonumber)==$h' >/dev/null; then
    scheduled=yes; break
  fi
  sleep .5
done
[[ "$scheduled" == yes ]]
echo "Private governance scheduled v0.24.0 at $H, current height $(height)"
deadline=$((SECONDS+170))
restarts=0
finished=no
while (( SECONDS < deadline )); do
  if "$restart_before" && (( restarts == 0 )) && grep -q "halt per configuration height $H" "$log"; then
    # A configured halt stops consensus but leaves the RPC process running.
    stop_node
  fi
  if [[ -z "$pid" ]] || ! kill -0 "$pid" 2>/dev/null; then
    if [[ -n "$pid" ]]; then wait "$pid" || :; pid=; fi
    [[ "$restarts" == 0 ]]
    if "$restart_before"; then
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
if "$restart_before"; then
  [[ "$restarts" == 1 && -f "$info.stale-v0.23.0-at-$((H-1))" ]]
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
