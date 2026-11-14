#!/usr/bin/env bash
# Tests for scripts/reconcile-cosmovisor-current.sh.
# Usage: bash tests/reconcile-cosmovisor-current.test.sh   (needs bash, jq)
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
RECONCILER="${RECONCILER:-$REPO/scripts/reconcile-cosmovisor-current.sh}"
# shellcheck disable=SC1091
source "$REPO/scripts/upgrades.conf.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/fake-chain-height" <<'EOF'
#!/usr/bin/env bash
if [ "$TEST_APP_HEIGHT" = "fail" ]; then
  echo "open application.db: resource temporarily unavailable" >&2
  exit 1
fi
echo "$TEST_APP_HEIGHT"
EOF
chmod +x "$WORK/fake-chain-height"

failures=0
case_name=""
home=""
output=""
status=0

# setup NAME APP_HEIGHT CURRENT_TARGET  (CURRENT_TARGET "" = no symlink)
setup() {
  case_name="$1"
  home="$WORK/$1"
  mkdir -p "$home/data" "$home/cosmovisor/genesis/bin"
  printf '#!/bin/sh\n' > "$home/cosmovisor/genesis/bin/structsd"
  chmod +x "$home/cosmovisor/genesis/bin/structsd"
  local entry
  for entry in "${UPGRADES[@]}"; do
    mkdir -p "$home/cosmovisor/upgrades/${entry%%:*}/bin"
    printf '#!/bin/sh\n' > "$home/cosmovisor/upgrades/${entry%%:*}/bin/structsd"
    chmod +x "$home/cosmovisor/upgrades/${entry%%:*}/bin/structsd"
  done
  if [ -n "$3" ]; then
    ln -s "$3" "$home/cosmovisor/current"
  fi
  export TEST_APP_HEIGHT="$2"
}

data_info() {
  printf '{"name":"%s","time":"0001-01-01T00:00:00Z","height":%s}' "$1" "$2" > "$home/data/upgrade-info.json"
}

run() {
  status=0
  output="$(STRUCTS_PATH="$home" STRUCTS_CHAIN_HEIGHT_CMD="$WORK/fake-chain-height" bash "$RECONCILER" 2>&1)" || status=$?
}

fail() {
  echo "FAIL [$case_name]: $*"
  echo "$output" | sed 's/^/    | /'
  failures=$((failures + 1))
}

expect_status() { [ "$status" -eq "$1" ] || fail "exit status $status, want $1"; }
expect_current() {
  local got
  got="$(readlink "$home/cosmovisor/current" 2>/dev/null || echo none)"
  [ "$got" = "$1" ] || fail "current -> $got, want $1"
}
expect_output() { grep -qF -- "$1" <<<"$output" || fail "output missing: $1"; }
expect_data_info() { [ -f "$home/data/upgrade-info.json" ] || fail "data/upgrade-info.json was removed"; }
expect_no_data_info() { [ ! -f "$home/data/upgrade-info.json" ] || fail "data/upgrade-info.json still present"; }
expect_current_info_name() {
  local got
  got="$(jq -r .name "$home/cosmovisor/upgrades/$1/upgrade-info.json" 2>/dev/null || echo missing)"
  [ "$got" = "$1" ] || fail "upgrades/$1/upgrade-info.json names $got"
}

# The incident: full node inside the v0.20.0 window, batch watcher staged
# v0.21.0, restart flipped current to v0.21.0. Must go back to v0.20.0.
setup report-regression 1800656 upgrades/v0.21.0
printf '{"height":"0","round":0,"step":0}' > "$home/data/priv_validator_state.json"
data_info v0.21.0 2283000
run
expect_status 0
expect_current upgrades/v0.20.0
expect_no_data_info
[ -f "$home/data/upgrade-info.json.premature-v0.21.0-at-1800656" ] || fail "premature file not kept aside"
expect_output "rollback --home"

# The restart that caused the incident: current is still right and must stay.
setup premature-plan-no-flip 1800656 upgrades/v0.20.0
data_info v0.21.0 2283000
run
expect_status 0
expect_current upgrades/v0.20.0
expect_no_data_info

# Halt at an upgrade height: x/upgrade wrote the plan, app committed H-1.
setup halt-at-upgrade 1732283 upgrades/v0.19.0
printf '{"name":"v0.20.0","time":"0001-01-01T00:00:00Z","height":1732284,"info":"{\\"binaries\\":{}}"}' > "$home/data/upgrade-info.json"
run
expect_status 0
expect_current upgrades/v0.20.0
expect_data_info
jq -e '.info' "$home/cosmovisor/upgrades/v0.20.0/upgrade-info.json" >/dev/null || fail "chain-written plan not copied to current"

# Boundaries: the plan binary runs from its height, never before.
setup one-block-before 2282998 upgrades/v0.20.0
run
expect_current upgrades/v0.20.0
setup at-plan-height 2282999 upgrades/v0.20.0
run
expect_current upgrades/v0.21.0
expect_current_info_name v0.21.0

# Fresh volume.
setup fresh-volume 0 ""
run
expect_status 0
expect_current genesis

# Chain data wiped (chain-id change) but current left on the last upgrade.
setup data-wiped 0 upgrades/v0.21.0
run
expect_status 0
expect_current genesis

# Past the last known plan.
setup past-last-plan 3621600 upgrades/v0.22.0
run
expect_status 0
expect_current upgrades/v0.23.0

# Chain requests a plan this image does not have.
setup unknown-plan 2999999 upgrades/v0.21.0
data_info v0.24.0 3000000
run
expect_status 0
expect_current upgrades/v0.21.0
expect_data_info
expect_output "does not know"

# Height unreadable: never guess.
setup height-unreadable fail upgrades/v0.20.0
data_info v0.21.0 2283000
run
expect_status 1
expect_current upgrades/v0.20.0
expect_data_info
expect_output "leaving cosmovisor/current unchanged"

setup height-garbage "not-a-number" upgrades/v0.20.0
run
expect_status 1
expect_current upgrades/v0.20.0

setup height-overflow 9223372036854775807 upgrades/v0.21.0
run
expect_status 1
expect_current upgrades/v0.21.0

# v0.22 must execute H, but never H-1. A pre-staged plan is not activation.
setup v022-before-boundary 3352998 upgrades/v0.22.0
data_info v0.22.0 3353000
run
expect_status 0
expect_current upgrades/v0.21.0
expect_no_data_info

setup v022-at-boundary 3352999 upgrades/v0.21.0
data_info v0.22.0 3353000
run
expect_status 0
expect_current upgrades/v0.22.0
expect_current_info_name v0.22.0
expect_data_info
run
expect_status 0
expect_current upgrades/v0.22.0

setup v022-after-boundary 3353000 upgrades/v0.21.0
run
expect_status 0
expect_current upgrades/v0.22.0

setup v022-binary-missing 3352999 upgrades/v0.21.0
rm "$home/cosmovisor/upgrades/v0.22.0/bin/structsd"
run
expect_status 1
expect_current upgrades/v0.21.0

setup v022-plan-height-mismatch 3352999 upgrades/v0.21.0
data_info v0.22.0 3352999
run
expect_status 1
expect_current upgrades/v0.21.0
expect_data_info
expect_output "differs from the image upgrade schedule"

setup v022-current-info-height-mismatch 3353001 upgrades/v0.22.0
printf '{"name":"v0.22.0","height":1}' > "$home/cosmovisor/upgrades/v0.22.0/upgrade-info.json"
run
expect_status 0
[ "$(jq -r .height "$home/cosmovisor/upgrades/v0.22.0/upgrade-info.json")" = 3353000 ] || fail "selected upgrade height not repaired"

# v0.23 must execute H, but never H-1. A pre-staged plan is not activation.
setup v023-before-boundary 3621498 upgrades/v0.23.0
data_info v0.23.0 3621500
run
expect_status 0
expect_current upgrades/v0.22.0
expect_no_data_info

setup v023-at-boundary 3621499 upgrades/v0.22.0
data_info v0.23.0 3621500
run
expect_status 0
expect_current upgrades/v0.23.0
expect_current_info_name v0.23.0
expect_data_info
run
expect_status 0
expect_current upgrades/v0.23.0

setup v023-after-boundary 3621500 upgrades/v0.22.0
run
expect_status 0
expect_current upgrades/v0.23.0

setup v023-binary-missing 3621499 upgrades/v0.22.0
rm "$home/cosmovisor/upgrades/v0.23.0/bin/structsd"
run
expect_status 1
expect_current upgrades/v0.22.0

setup v023-plan-height-mismatch 3621499 upgrades/v0.22.0
data_info v0.23.0 3621499
run
expect_status 1
expect_current upgrades/v0.22.0
expect_data_info
expect_output "differs from the image upgrade schedule"

setup v023-current-info-height-mismatch 3621501 upgrades/v0.23.0
printf '{"name":"v0.23.0","height":1}' > "$home/cosmovisor/upgrades/v0.23.0/upgrade-info.json"
run
expect_status 0
[ "$(jq -r .height "$home/cosmovisor/upgrades/v0.23.0/upgrade-info.json")" = 3621500 ] || fail "selected upgrade height not repaired"

# Required binary missing from the volume: refuse to start.
setup binary-missing 1800656 upgrades/v0.19.0
rm "$home/cosmovisor/upgrades/v0.20.0/bin/structsd"
run
expect_status 1
expect_current upgrades/v0.19.0

# Idempotent.
setup idempotent 1800656 upgrades/v0.20.0
run
run
expect_status 0
expect_current upgrades/v0.20.0
expect_output "cosmovisor/current -> upgrades/v0.20.0 (committed height: 1800656)"

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)"
  exit 1
fi
echo "All reconciler tests passed"
