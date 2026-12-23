#!/usr/bin/env bash
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cat > "$WORK/structsd" <<'EOF'
#!/usr/bin/env bash
[ "$1" = status ] || exit 1
printf '%s' "$STATUS_JSON"
exit "$STATUS_RC"
EOF
chmod +x "$WORK/structsd"
export PATH="$WORK:$PATH"

check() {
  local result=unhealthy
  if STATUS_JSON="$2" STATUS_RC="${3:-0}" bash "$REPO/scripts/health-check-sync-state.sh" 2>/dev/null; then
    result=healthy
  fi
  if [ "$result" != "$1" ]; then
    echo "FAIL: expected $1 for status '$2' with exit code ${3:-0}" >&2
    exit 1
  fi
}

check healthy '{"sync_info":{"catching_up":false}}'
check healthy '{"SyncInfo":{"catching_up":false}}'
check unhealthy '{"sync_info":{"catching_up":true}}'
check unhealthy '{"sync_info":{"catching_up":"false"}}'
check unhealthy '{"sync_info":{"catching_up":false}}' 1
check unhealthy '{}'
check unhealthy ''
check unhealthy '{'
echo 'PASS: only a successful, synced status is healthy'
