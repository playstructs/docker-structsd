#!/usr/bin/env bash
# Download, verify, and install an official structsd upgrade binary for cosmovisor.
# Usage: install-upgrade-binary.sh <plan-name> <version> <sha256> [release-tag]
#
# <plan-name>   on-chain x/upgrade plan name; also the cosmovisor upgrades/<dir>.
# <version>     version string in the release filename (structsd-<version>-...).
# <sha256>      linux/amd64 tarball sha256 from the governance proposal.
# [release-tag] GitHub release tag to download from. Defaults to <plan-name>.
#               Override when the plan-name binary ships under a different
#               release tag, e.g. a hotfix: plan v0.19.0 binary lives in the
#               v0.19.1 release -> install-upgrade-binary.sh v0.19.0 0.19.1 <sha> v0.19.1
set -euo pipefail

if [ "$#" -lt 3 ] || [ "$#" -gt 4 ]; then
  echo "Usage: $0 <plan-name> <version> <sha256> [release-tag]" >&2
  exit 1
fi

UPGRADE_NAME="$1"
UPGRADE_VERSION="$2"
UPGRADE_SHA256="$3"
RELEASE_TAG="${4:-$UPGRADE_NAME}"
DEST="${STRUCTS_IMAGE_COSMOVISOR_DIR:-/opt/structs/cosmovisor}/upgrades/${UPGRADE_NAME}/bin/structsd"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
curl -fsSL --retry 3 -o "$WORK/structsd.tar.gz" \
  "https://github.com/playstructs/structsd/releases/download/${RELEASE_TAG}/structsd-${UPGRADE_VERSION}-linux-amd64.tar.gz"
echo "${UPGRADE_SHA256}  $WORK/structsd.tar.gz" | sha256sum -c -
tar -xzf "$WORK/structsd.tar.gz" -C "$WORK"
UPGRADE_BIN="$(find "$WORK" -type f -name structsd)"
if [ -z "$UPGRADE_BIN" ] || [[ "$UPGRADE_BIN" == *$'\n'* ]]; then
  echo "FATAL: release archive must contain exactly one structsd binary" >&2
  exit 1
fi
chmod 0755 "$UPGRADE_BIN"
ACTUAL_VERSION="$("$UPGRADE_BIN" version)"
if [ "${ACTUAL_VERSION#v}" != "${UPGRADE_VERSION#v}" ]; then
  echo "FATAL: expected structsd ${UPGRADE_VERSION}, archive reports ${ACTUAL_VERSION}" >&2
  exit 1
fi
mkdir -p "$(dirname "$DEST")"
install -m 0755 "${UPGRADE_BIN}" "$DEST"
echo "Installed ${UPGRADE_NAME}: structsd ${ACTUAL_VERSION} (${UPGRADE_SHA256})"
