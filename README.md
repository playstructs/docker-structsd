# docker-structsd

[Docker](https://www.docker.com) container for running the [Structs Consensus Engine](https://github.com/playstructs/structsd/). 

Docker Hub: [https://hub.docker.com/r/structs/structsd/](https://hub.docker.com/r/structs/structsd/)

## Structs
In the distant future the species of the galaxy are embroiled in a race for Alpha Matter, the rare and dangerous substance that fuels galactic civilization. Players take command of Structs, a race of sentient machines, and must forge alliances, conquer enemies and expand their influence to control Alpha Matter and the fate of the galaxy.

# How to Build

```
git clone git@github.com:playstructs/docker-structsd.git
cd docker-structsd
docker build --platform linux/amd64 -t structs/structsd:v0.23.0 .
```

This image currently packages linux/amd64 binaries. The genesis source is pinned to `4044d4678111c6ce6fa95016f94807f22bb51b99` on `111b`; later binaries use verified release archives.

To preserve historical executables from an already audited image and avoid rebuilding them, pass `--build-arg HISTORICAL_IMAGE=structs/structsd@sha256:<verified-digest>`. Mutable tags are refused for this build argument. This path retains that image's genesis/history, configuration and height-reader tool, then installs the current scripts and v0.22/v0.23 binaries. Review those retained artifacts first; use the full default build when changing them. Record the base digest and resulting image ID. Neither build command activates the new binary on a running node.

# How to Use this Image

## Quickstart

The following will run the latest Structs consensus server.

```
docker run -d --restart unless-stopped -p 26656:26656 --name=structsd structs/structsd:latest
```

`--restart unless-stopped` is required for unattended recovery when Cosmovisor exits, including the upgrade boundary where its RPC-height check can no longer reach the halted application (see "Cosmovisor and chain upgrades" below).

## Interactive

A good way to run for development and for continual monitoring is to attach to the terminal:

```
docker run -it --rm -p 26656:26656 --name=structsd structs/structsd:latest
```

# Cosmovisor and chain upgrades

This image runs `structsd` under [cosmovisor](https://docs.cosmos.network/main/build/tooling/cosmovisor), with a committed-height startup reconciler and Docker restart policy so planned upgrades can proceed without manual binary selection.

The genesis binary plus every known upgrade binary are baked into the image:

- **Genesis binary** — built from the `structsd` `111b` branch with Ignite. Cosmovisor runs this from block 0 until the first upgrade fires.
- **Upgrade binary `v0.16.0`** — official linux/amd64 tarball from the [v0.16.0 GitHub release](https://github.com/playstructs/structsd/releases/tag/v0.16.0). Switches at height **385730**.
- **Upgrade binary `v0.17.0`** — [v0.17.0](https://github.com/playstructs/structsd/releases/tag/v0.17.0). Height **867678**.
- **Upgrade binary `v0.18.0`** — [v0.18.0](https://github.com/playstructs/structsd/releases/tag/v0.18.0). Height **1173255**.
- **Upgrade binary `v0.19.0`** — plan `v0.19.0` ships the `0.19.1` binary from the [v0.19.1 GitHub release](https://github.com/playstructs/structsd/releases/tag/v0.19.1). Height **1335904**.
- **Upgrade binary `v0.20.0`** — [v0.20.0](https://github.com/playstructs/structsd/releases/tag/v0.20.0). Height **1732284**.
- **Upgrade binary `v0.21.0`** — [v0.21.0](https://github.com/playstructs/structsd/releases/tag/v0.21.0). Height **2283000**.
- **Upgrade binary `v0.22.0`** — [v0.22.0](https://github.com/playstructs/structsd/releases/tag/v0.22.0). Height **3353000** on `structstestnet-111`. The linux/amd64 archive SHA256 is `321d001eb9dc75897271353043fe0914f6532f70a90232a67dc0213d0df4e135`.

- **Upgrade binary `v0.23.0`** — [v0.23.0](https://github.com/playstructs/structsd/releases/tag/v0.23.0). Governance proposal **8**, height **3621500** on `structstestnet-111`. The official linux/amd64 archive SHA256 is `0ca5e21910cbb8f3d84392acb1bd056dc302d8e11454cf7c13629b9c9ac54890`.

Each upgrade tarball is verified at build time against the sha256 from the matching on-chain governance proposal (or the official release `checksums.txt` when that is the source). The installer requires exactly one binary and a successful matching `version` result before replacing the installed file. The runtime list of plan names and heights lives in [`scripts/upgrades.conf.sh`](scripts/upgrades.conf.sh).

At container start, `scripts/start.sh` syncs all binaries into `$STRUCTS_PATH/cosmovisor/` (idempotent), runs `scripts/reconcile-cosmovisor-current.sh` to point `cosmovisor/current` at the right binary, then `exec`s `cosmovisor run start --home $STRUCTS_PATH`.

The reconciler selects the binary from chain state, not from `upgrade-info.json`. It reads the height the application last committed from `data/application.db` (via `structs-chain-height`, built from [`tools/chain-height`](tools/chain-height)) and picks the plan in `upgrades.conf.sh` that covers the next block. It moves `current` forward or backward as needed, and moves aside any `data/upgrade-info.json` whose plan height has not been reached yet. If the height cannot be read, it leaves `current` unchanged and refuses startup. A locked, unreadable or unsupported database is not evidence that the existing link is safe. A reached chain-written plan that disagrees with the configured height also refuses startup.

At the plan height, `x/upgrade` writes `data/upgrade-info.json` and halts the old binary with `UPGRADE "vX.Y.Z" NEEDED`. With `DAEMON_RESTART_AFTER_UPGRADE=true`, Cosmovisor can switch to the staged binary inside the same container. The pinned v1.7.0 supervisor also requires an RPC status height at least H: if that query fails after the halt, or still reports H-1, Cosmovisor exits instead. Docker's `restart: unless-stopped` then invokes the startup reconciler, which selects the correct binary from committed state. Both paths are tested; no download at activation is needed.

For v0.23, committed height **3621498** selects v0.22 for the next block; **3621499** selects v0.23 to execute block 3621500; **3621500** and later retain v0.23. Merely installing this image before H does not execute the v0.23 application early.

The image does not use `cosmovisor add-batch-upgrade`. Its watcher writes the next plan into `data/upgrade-info.json` as soon as the previous plan passes, hundreds of thousands of blocks early, and earlier versions of the reconciler trusted that file. A restart in that window switched full nodes to the next binary early, which commits a non-canonical app hash and stalls blocksync with `wrong Block.Header.AppHash`. `start.sh` removes the batch files from existing volumes.

Run `bash tests/reconcile-cosmovisor-current.test.sh`, `bash tests/install-upgrade-binary.test.sh`, and `go test ./...` from `tools/chain-height` (needs `bash`, `jq`, `sha256sum` and Go). The Go suite exercises the reconciler against real temporary LevelDB stores, including a locked database.

Test the built image without a live volume or network:

```bash
docker run --rm --platform linux/amd64 --network none --entrypoint bash \
  --mount type=bind,src="$PWD/tests",dst=/tests,readonly \
  structs/structsd:v0.23.0 /tests/image.test.sh
docker run --rm --platform linux/amd64 --network none --entrypoint bash \
  --mount type=bind,src="$PWD/tests",dst=/tests,readonly \
  structs/structsd:v0.23.0 /tests/cosmovisor.test.sh
```

These cover binary staging, boundary selection, restart behavior, and the real supervisor's handoff using simulated application scripts. They do not replace a full chain-state upgrade rehearsal or prove downstream database/client readiness.

Roll out a new image **before** the next on-chain upgrade height. Use a versioned tag (e.g. `structs/structsd:v0.23.0`) and record/pin its immutable digest. Recreate only the node service, preserve its chain volume and restart policy, then verify that the executing binary still matches the committed-height boundary and that blocks continue advancing.

## Cosmovisor environment knobs

| Variable | Default | Notes |
| --- | --- | --- |
| `DAEMON_NAME` | `structsd` | Must match the binary file name under `cosmovisor/*/bin/`. |
| `DAEMON_HOME` | `/root/.structs` | Same as `STRUCTS_PATH`; cosmovisor looks for `cosmovisor/` under this path. |
| `DAEMON_RESTART_AFTER_UPGRADE` | `true` | Required so the container does not exit after the upgrade swap. |
| `DAEMON_ALLOW_DOWNLOAD_BINARIES` | `false` | Image is hermetic; the upgrade binary is baked in. |
| `UNSAFE_SKIP_BACKUP` | `true` | Skips tarballing `data/` before upgrade. Set to `false` for an extra safety net (slow on a long-lived chain). Take a manual volume snapshot before upgrade heights regardless. |

## Adding a future upgrade

The repo has one source of truth for known upgrades — [`scripts/upgrades.conf.sh`](scripts/upgrades.conf.sh) — and one place that downloads the binary at build time (`Dockerfile`). When a governance proposal lands:

1. Add one line to [`scripts/upgrades.conf.sh`](scripts/upgrades.conf.sh):
   ```bash
   UPGRADES=(
     "v0.16.0:385730"
     "v0.17.0:867678"
     "v0.18.0:1173255"
     "v0.19.0:1335904"
     "v0.20.0:1732284"
     "v0.21.0:2283000"
     "v0.22.0:3353000"
     "v0.23.0:3621500"
     "v0.23.0:NEW_HEIGHT"
   )
   ```
2. Add one line to the upgrade `RUN` in the [`Dockerfile`](Dockerfile), using the sha256 from the governance proposal:
   ```
   # Normal case (release tag == on-chain plan name):
   /root/scripts/install-upgrade-binary.sh v0.24.0 0.24.0 <sha256>

   # When the plan-name binary ships under a different release tag (e.g. a hotfix),
   # pass the release tag as an optional 4th arg. Here the v0.19.0 plan binary
   # lives in the v0.19.1 GitHub release:
   /root/scripts/install-upgrade-binary.sh v0.19.0 0.19.1 <sha256> v0.19.1
   ```
   The first arg is the on-chain plan name (and the `cosmovisor/upgrades/<dir>`), the second is the version in the release filename, the third is the tarball sha256, and the optional fourth overrides the GitHub release tag (defaults to the plan name).
3. Rebuild and roll before the upgrade height. The reconciler picks the right binary based on chain state.

`scripts/start.sh` and `scripts/reconcile-cosmovisor-current.sh` both source `upgrades.conf.sh`, so binary staging, pre-flight checks, and drift correction derive from the same schedule. Compose does not need separate plan-name/height settings; update its image reference when pinning the new artifact.

The genesis binary stays `111b` so fresh syncs from block 0 still work through all historical upgrade heights.

## Stuck after an upgrade?

Every start logs the selection, for example `cosmovisor/current -> upgrades/v0.20.0 (committed height: 1912301)`. Check that line first.

- **Restart loop with `UPGRADE "vX.Y.Z" NEEDED at height: N`:** the image does not contain that plan. Add it to `upgrades.conf.sh` and the Dockerfile, rebuild, and redeploy. The reconciler logs `chain requested upgrade ... which this image does not know` in this case.
- **Stalled with `wrong Block.Header.AppHash` in blocksync:** the node executed a block with the wrong binary (for example on an image older than the height-based reconciler). With the new image the reconciler repoints `current` and logs a warning. The last committed block is still bad and must be rolled back once, with the container stopped and the correct binary (the one `current` points to):

  ```bash
  docker compose stop structsd
  docker run --rm --entrypoint bash -v structsd-chaindata:/root/.structs structs/structsd:latest -c \
    '/root/.structs/cosmovisor/current/bin/structsd rollback --home /root/.structs'
  docker compose start structsd
  ```

  On an image older than the height-based reconciler, first move `data/upgrade-info.json` aside and run `ln -sfn upgrades/<correct plan> /root/.structs/cosmovisor/current`, or the next start switches back to the wrong binary.
- **`could not read committed chain height`:** the reconciler left `current` unchanged and stopped startup. Check the reported database/backend error and whether another process holds `data/application.db`; do not bypass the check by forcing a newer link.

`STRUCTS_UPGRADE_NAME` is **not** used by this image. Do not add it to compose; older docs that reference it are out of date.

# Learn more

- [Structs](https://playstructs.com)
- [Structs Beta](https://beta.playstructs.com)
- [Project Wiki](https://watt.wiki)
- [@PlayStructs Twitter](https://twitter.com/playstructs)


# License

Copyright 2021 [Slow Ninja Inc](https://slow.ninja).

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

[http://www.apache.org/licenses/LICENSE-2.0](http://www.apache.org/licenses/LICENSE-2.0)

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
