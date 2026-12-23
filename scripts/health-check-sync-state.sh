#!/usr/bin/env bash

set -euo pipefail

# Accept only an explicit false from a successful status query. During a
# restart the RPC can be unavailable or return an incomplete response.
structsd status | jq -e '(.sync_info // .SyncInfo).catching_up == false' >/dev/null
