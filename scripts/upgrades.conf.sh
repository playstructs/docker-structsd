# Single source of truth for chain upgrades known to this image.
# Format: NAME:HEIGHT (NAME must match the on-chain x/upgrade plan name exactly).
#
# When a governance proposal lands:
#   1) Add a line below.
#   2) Add an install-upgrade-binary.sh line to the Dockerfile with the SHA256
#      from the proposal so the binary is baked into the image.
#
# Build-time SHA256s stay in the Dockerfile so they remain human-reviewable
# against governance, separate from this runtime config.
#
# This file is sourced by:
#   - scripts/start.sh (derives KNOWN_UPGRADES, stages binaries, pre-flight checks)
#   - scripts/reconcile-cosmovisor-current.sh (selects the binary for the next block by height)
#   - scripts/check-upgrade-plan.sh (checks a live handoff before Cosmovisor swaps binaries)
# The historical boundaries are final. For the pending release also verify
# the scheduled or completed plan at the committed application version.
GOVERNED_UPGRADE="v0.24.0:4796000"
UPGRADES=(
  "v0.16.0:385730"
  "v0.17.0:867678"
  "v0.18.0:1173255"
  "v0.19.0:1335904"
  "v0.20.0:1732284"
  "v0.21.0:2283000"
  "v0.22.0:3353000"
  "v0.23.0:3621500"
  "$GOVERNED_UPGRADE"
)
