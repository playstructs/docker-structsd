#!/usr/bin/env bash
# Host-side test. Usage: bash tests/v024-catchup.test.sh local-image:tag
# The only mount is this directory. Both nodes use ephemeral container data.
set -euo pipefail
[[ $# == 1 && -n "$1" && "$1" != -* ]] || { echo "Usage: $0 IMAGE" >&2; exit 2; }
tests="$(cd "$(dirname "$0")" && pwd)"
id=$(docker create --pull never --platform linux/amd64 --network none --restart unless-stopped \
  --entrypoint bash --mount type=bind,src="$tests",dst=/tests,readonly \
  "$1" /tests/v024-catchup-node.sh)
cleanup() {
  if (( $? != 0 )); then docker logs --tail 40 "$id" >&2 || :; fi
  docker rm -f "$id" >/dev/null
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

docker start "$id" >/dev/null
echo "Waiting for the packaged follower to reach the upgrade while catching up"
deadline=$((SECONDS+360))
while (( SECONDS < deadline )); do
  count=$(docker inspect --format '{{.RestartCount}}' "$id")
  if (( count > 1 )); then echo 'Unexpected restart loop' >&2; exit 1; fi
  if (( count == 1 )) && docker exec "$id" test -f /tmp/v024-catchup/restarted 2>/dev/null; then
    docker exec "$id" bash /tests/v024-catchup-node.sh verify
    [[ "$(docker inspect --format '{{.RestartCount}}' "$id")" == 1 ]]
    echo 'PASS: Docker restarted the follower once at committed height 4795999'
    exit 0
  fi
  sleep 2
done
echo 'Timed out waiting for the Docker upgrade restart' >&2
exit 1
