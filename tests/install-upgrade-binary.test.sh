#!/usr/bin/env bash
# Offline installer tests; fixtures use no real chain binary or node home.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/tools" "$WORK/tmp"
export TMPDIR="$WORK/tmp" STRUCTS_IMAGE_COSMOVISOR_DIR="$WORK/image"
export TEST_CURL_URL="$WORK/url"

cat > "$WORK/tools/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "${TEST_CURL_FAIL:-0}" = 1 ]; then exit 22; fi
dest=""
while [ "$#" -gt 0 ]; do
  if [ "$1" = -o ]; then dest="$2"; shift 2; else url="$1"; shift; fi
done
printf '%s' "$url" > "$TEST_CURL_URL"
cp "$TEST_ARCHIVE" "$dest"
EOF
chmod +x "$WORK/tools/curl"
export PATH="$WORK/tools:$PATH"

archive() {
  rm -rf "$WORK/fixture"
  mkdir -p "$WORK/fixture/bin"
  printf '#!/usr/bin/env bash\n[ "$1" = version ] || exit 9\nprintf "%%s\\n" "%s"\n' "$1" > "$WORK/fixture/bin/structsd"
  export TEST_ARCHIVE="$WORK/release.tar.gz"
}

pack() {
  tar -czf "$TEST_ARCHIVE" -C "$WORK/fixture" .
  checksum="$(sha256sum "$TEST_ARCHIVE")"
  checksum="${checksum%% *}"
}

refuse() {
  local label="$1"
  shift
  if bash "$REPO/scripts/install-upgrade-binary.sh" "$@" > "$WORK/output" 2>&1; then
    echo "FAIL: $label accepted" >&2; exit 1
  fi
  [ "$("$WORK/image/upgrades/v0.22.0/bin/structsd" version)" = 0.22.0 ] || { echo "FAIL: $label overwrote existing binary" >&2; exit 1; }
  [ -z "$(ls -A "$WORK/tmp")" ] || { echo "FAIL: $label left download files" >&2; exit 1; }
  echo "PASS: $label refused without replacing installed binary"
}

archive 0.22.0
pack
bash "$REPO/scripts/install-upgrade-binary.sh" v0.22.0 0.22.0 "$checksum"
[ "$("$WORK/image/upgrades/v0.22.0/bin/structsd" version)" = 0.22.0 ]
[ "$(cat "$TEST_CURL_URL")" = 'https://github.com/playstructs/structsd/releases/download/v0.22.0/structsd-0.22.0-linux-amd64.tar.gz' ]
[ -z "$(ls -A "$WORK/tmp")" ]
echo 'PASS: checksum and version verified before install'

refuse checksum v0.22.0 0.22.0 "$(printf '%064d' 0)"
TEST_CURL_FAIL=1 refuse download v0.22.0 0.22.0 "$checksum"
archive 0.21.0
pack
refuse version v0.22.0 0.22.0 "$checksum"
printf '#!/usr/bin/env bash\nexit 9\n' > "$WORK/fixture/bin/structsd"
pack
refuse executable v0.22.0 0.22.0 "$checksum"
archive 0.22.0
cp "$WORK/fixture/bin/structsd" "$WORK/fixture/structsd"
pack
refuse ambiguous-archive v0.22.0 0.22.0 "$checksum"
rm "$WORK/fixture/bin/structsd" "$WORK/fixture/structsd"
pack
refuse missing-binary v0.22.0 0.22.0 "$checksum"

archive 0.19.1
pack
bash "$REPO/scripts/install-upgrade-binary.sh" v0.19.0 0.19.1 "$checksum" v0.19.1
[ "$("$WORK/image/upgrades/v0.19.0/bin/structsd" version)" = 0.19.1 ]
[ "$(cat "$TEST_CURL_URL")" = 'https://github.com/playstructs/structsd/releases/download/v0.19.1/structsd-0.19.1-linux-amd64.tar.gz' ]
echo 'PASS: historical hotfix keeps its on-chain plan directory'
