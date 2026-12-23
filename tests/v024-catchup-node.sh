#!/usr/bin/env bash
# Inside the disposable container. The reference validator switches directly.
# The follower uses the image entrypoint as PID 1 and must recover on its own.
set -Eeuo pipefail
umask 077
WORK=/tmp/v024-catchup
source /tests/v024-common.sh
mkdir -p "$WORK"
reference="$rpc"
peer=http://127.0.0.1:27657
fhome="$WORK/follower"
follow="$fhome/.structs"

block_record() {
  curl -fsS --max-time 5 "$1/block?height=$2" |
    jq -erc --arg h "$2" --arg id "$STRUCTS_CHAIN_ID" '
      .result | select(.block.header.height==$h and .block.header.chain_id==$id) |
      [.block_id.hash,.block.header.app_hash,.block.header.last_results_hash] | select(all(.[]; length>0))'
}

if [[ "${1:-}" == verify ]]; then
  export HOME="$fhome" STRUCTS_PATH="$follow" DAEMON_HOME="$follow"
  rpc=$peer
  deadline=$((SECONDS+150))
  until h=$(height) && (( h >= H+15 )); do
    (( SECONDS < deadline )) || { echo 'Follower stalled' >&2; exit 1; }
    sleep 1
  done
  [[ "$(structsd version)" == 0.24.0 ]]
  rpc_get status | jq -e '(.result.validator_info.voting_power|tonumber)==0' >/dev/null
  applied
  echo "PASS: nonvalidator applied v0.24.0 at $H and reached $h"
  for h in $((H-1)) "$H" $((H+1)) $((H+10)); do
    expected=$(block_record "$reference" "$h")
    actual=$(block_record "$peer" "$h")
    [[ "$expected" == "$actual" ]]
    echo "PASS: identical block, app and results hashes at $h $actual"
  done
  exit 0
fi

start_validator() {
  log="$WORK/validator-${1##*/}.log"
  "$1" start --home "$STRUCTS_PATH" $STRUCTSD_ARGUMENTS >"$log" 2>&1 &
  pid=$!
  wait_height "$2"
}

if [[ ! -f "$WORK/seeded" ]]; then
  init_chain
  mkdir -p "$fhome"
  HOME="$fhome" "$old" init follower --chain-id "$STRUCTS_CHAIN_ID" --home "$follow" >"$log" 2>&1
  # Share only genesis. The follower has its own node and validator keys.
  cp "$genesis" "$follow/config/genesis.json"
  for home in "$STRUCTS_PATH" "$follow"; do
    sed -i 's/^addr_book_strict = .*/addr_book_strict = false/;s/^allow_duplicate_ip = .*/allow_duplicate_ip = true/;s/^pprof_laddr = .*/pprof_laddr = ""/' "$home/config/config.toml"
  done
  sed -i 's|^node = .*|node = "tcp://127.0.0.1:27657"|' "$follow/config/client.toml"
  mkdir -p "$follow/status"
  printf '%s' "$STRUCTS_CHAIN_ID" > "$follow/status/network"
fi
ref_id=$("$old" comet show-node-id --home "$STRUCTS_PATH")
STRUCTSD_ARGUMENTS="${STRUCTSD_ARGUMENTS/--pruning nothing/--pruning default}"
follow_args="--minimum-gas-prices 0ualpha --p2p.laddr tcp://127.0.0.1:27656 --p2p.pex=false
  --p2p.persistent_peers $ref_id@127.0.0.1:26656 --rpc.laddr tcp://127.0.0.1:27657
  --api.enable=true --api.address tcp://127.0.0.1:1417 --grpc.address 127.0.0.1:9190
  --grpc-web.enable=false --pruning default"

if [[ ! -f "$WORK/seeded" ]]; then
  start_validator "$old" $((init_h+5))
  # Seed a v0.23 LevelDB over loopback and stop the follower before the vote.
  (
    rpc=$peer
    log="$WORK/seed.log"
    HOME="$fhome" DAEMON_HOME="$follow" STRUCTS_PATH="$follow" \
      "$old" start --home "$follow" $follow_args >"$log" 2>&1 &
    pid=$!
    trap cleanup EXIT
    wait_height $((init_h+6))
    rpc_get status | jq -e '(.result.validator_info.voting_power|tonumber)==0' >/dev/null
    stop_node
  )
  seed=$(structs-chain-height --home "$follow")
  (( seed > init_h && seed < H-15 ))
  echo "Seeded follower at $seed"
  printf '{"name":"v0.23.0","height":3621500}' > "$follow/data/upgrade-info.json"
  schedule_upgrade
  deadline=$((SECONDS+200))
  until jq -e --argjson h "$H" '.name=="v0.24.0" and .height==$h' "$info" >/dev/null 2>&1; do
    (( SECONDS < deadline )) || { echo 'Validator stalled' >&2; exit 1; }
    sleep .5
  done
  stop_node
  [[ "$(structs-chain-height --home "$STRUCTS_PATH")" == $((H-1)) ]]
  touch "$WORK/seeded"
else
  # A successful restart requires the old follower to have halted at the
  # scheduled plan, with only the preceding application height committed.
  [[ "$(structs-chain-height --home "$follow")" == $((H-1)) ]]
  jq -e --argjson h "$H" '.name=="v0.24.0" and .height==$h' "$follow/data/upgrade-info.json" >/dev/null
  touch "$WORK/restarted"
fi

start_validator "$new" $((H+23))
applied "$new"
export HOME="$fhome" STRUCTS_PATH="$follow" DAEMON_HOME="$follow" STRUCTSD_ARGUMENTS="$follow_args"
export DAEMON_GRPC_ADDRESS=127.0.0.1:9190 STRUCTS_API_ADDRESS=tcp://127.0.0.1:1417
exec bash /root/scripts/start.sh
