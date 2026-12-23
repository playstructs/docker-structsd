# docker-structsd

[Docker](https://www.docker.com) container for running the [Structs Consensus Engine](https://github.com/playstructs/structsd/). 

Docker Hub: [https://hub.docker.com/r/structs/structsd/](https://hub.docker.com/r/structs/structsd/)

## Structs
In the distant future the species of the galaxy are embroiled in a race for Alpha Matter, the rare and dangerous substance that fuels galactic civilization. Players take command of Structs, a race of sentient machines, and must forge alliances, conquer enemies and expand their influence to control Alpha Matter and the fate of the galaxy.

# How to Build

```
git clone git@github.com:playstructs/docker-structsd.git
cd docker-structsd
docker build --platform linux/amd64 --build-arg VCS_REF="$(git rev-parse HEAD)" -t structs/structsd:v0.24.0 .
```

This image currently packages linux/amd64 binaries. The genesis source is pinned to `4044d4678111c6ce6fa95016f94807f22bb51b99` on `111b`; later binaries use verified release archives.

To preserve historical executables from an already audited image, pass `--build-arg HISTORICAL_IMAGE=structs/structsd@sha256:<verified-digest>`. Mutable tags are refused. This path retains the base image's genesis through v0.21 binaries, configuration and Cosmovisor. Both build paths test and compile the read-only chain reader from this checkout with the chain's GoLevelDB version. Both install the current scripts and verified v0.22, v0.23 and v0.24 binaries. Review the retained artifacts first and use the full default build when changing them. Record the base digest and resulting image ID. Building an image leaves running nodes untouched.

# How to Use this Image

## Quickstart

The following will run the latest Structs consensus server.

```
docker run -d --restart unless-stopped -p 26656:26656 --name=structsd structs/structsd:latest
```

`--restart unless-stopped` is required for unattended recovery when Cosmovisor exits, including the upgrade boundary where its RPC-height check can no longer reach the halted application (see "Cosmovisor and chain upgrades" below).

An existing node home must have a `status/network` marker matching `STRUCTS_CHAIN_ID` (default `structstestnet-111`). If it is missing on a populated volume or names another chain, startup stops before changing the home. Verify the volume and its genesis before restoring a missing marker. Use a fresh volume for a different chain.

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
- **Upgrade binary `v0.24.0`** — [v0.24.0](https://github.com/playstructs/structsd/releases/tag/v0.24.0). Governance proposal **10**, height **4796000** on `structstestnet-111`. The official linux/amd64 archive SHA256 is `bd393e0c4836f79494fa7eadabe36123d4137113b684e34de52891f85ff24ddc`.

Each upgrade tarball is verified at build time against the sha256 from the matching on-chain governance proposal (or the official release `checksums.txt` when that is the source). The installer requires exactly one binary and a successful matching `version` result before replacing the installed file. The runtime list of plan names and heights lives in [`scripts/upgrades.conf.sh`](scripts/upgrades.conf.sh).

At container start, `scripts/start.sh` compares the staged binaries in `$STRUCTS_PATH/cosmovisor/` with the image and repairs missing or changed files. It runs `scripts/reconcile-cosmovisor-current.sh` to set `cosmovisor/current` and launches `cosmovisor run start --home $STRUCTS_PATH`. Both the CLI and health check follow the active binary through the switch.

The reconciler reads the last committed height from `data/application.db` using [`structs-chain-height`](tools/chain-height). It uses the historical schedule and committed `x/upgrade` state to select the binary for the next block. If the database is locked, unreadable or unsupported, startup stops with `current` unchanged. Startup also stops on a reached plan that conflicts with the image schedule.

The reconciler moves aside premature, stale or malformed `data/upgrade-info.json` files, including partial writes after a crash. It repairs the selected binary's local plan metadata. Neither file can authorize v0.24.0.

At the plan height H, `x/upgrade` writes `data/upgrade-info.json` and halts the old binary with `UPGRADE "vX.Y.Z" NEEDED`. With `DAEMON_RESTART_AFTER_UPGRADE=true`, Cosmovisor can switch to the staged binary inside the same container. If Cosmovisor exits, Docker's `restart: unless-stopped` invokes the startup reconciler.

Cosmovisor v1.7.0 can keep waiting for RPC to report height H if consensus stops while the old daemon stays alive. A watcher checks every five seconds. After the exact pending plan file has been present for 30 seconds, it requests a supervisor restart if the old binary is still selected and the database lock is still held. It leaves backups and pre-upgrade hooks alone once the daemon releases the lock. Startup verifies the committed state again. A broken CLI endpoint still needs correction for status and health checks.

### v0.24.0 activation

The image can run on v0.23.0 before the vote completes. Proposal 10 and the earlier proposal use the same plan name at different heights. Once voting ends, check the scheduled plan on a synced node before relying on automatic activation.

```bash
curl -fsS http://127.0.0.1:1317/cosmos/upgrade/v1beta1/current_plan |
  jq -e '.plan.name == "v0.24.0" and (.plan.height | tonumber) == 4796000'
```

| Last committed block | Next block | Committed upgrade state | Binary selected at startup |
| --- | --- | --- | --- |
| 4,795,998 | 4,795,999 | Any | v0.23.0 |
| 4,795,999 | 4,796,000 | v0.24.0 scheduled at 4,796,000 | v0.24.0 |
| 4,796,000 | 4,796,001 | v0.24.0 applied at 4,796,000 | v0.24.0 |
| 4,795,999 or later | Following block | Absent, cancelled or postponed | v0.23.0 |

The mandatory Cosmovisor pre-upgrade hook checks the name and height before a live switch. For v0.24.0, it also verifies the scheduled plan in the committed application database at 4,795,999. A conflicting plan such as `v0.24.0` at 4,763,000 stops the switch. Investigate the on-chain plan before restarting with a different schedule.

The image does not use `cosmovisor add-batch-upgrade`. Its watcher writes the next plan into `data/upgrade-info.json` as soon as the previous plan passes, hundreds of thousands of blocks early, and earlier versions of the reconciler trusted that file. A restart in that window switched full nodes to the next binary early, which commits a non-canonical app hash and stalls blocksync with `wrong Block.Header.AppHash`. `start.sh` removes the batch files from existing volumes.

### Testing the image

Run the offline tests from the repository root with Bash, jq, sha256sum and Go 1.26 or later. The Go suite exercises temporary LevelDB stores, including a locked database, multiple journals and committed IAVL upgrade records.

```bash
bash tests/network-config.test.sh
bash tests/reconcile-cosmovisor-current.test.sh
bash tests/install-upgrade-binary.test.sh
bash tests/health-check-sync-state.test.sh
(cd tools/chain-height && go test -count=1 ./...)
```

Run each image test in its own container with networking disabled.

```bash
run_node_test() {
  docker run --rm --platform linux/amd64 --network none --entrypoint bash \
    --mount type=bind,src="$PWD/tests",dst=/tests,readonly \
    structs/structsd:v0.24.0 "$@"
}
run_node_test /tests/image.test.sh
run_node_test /tests/cosmovisor.test.sh
run_node_test /tests/v024-upgrade.test.sh
run_node_test /tests/v024-upgrade.test.sh --restart-at-h-1
run_node_test /tests/v024-upgrade.test.sh --unreachable-status
run_node_test /tests/v024-upgrade.test.sh --no-plan
```

The single-validator tests cover a normal governance upgrade, a restart after committing 4,795,999 and a failed RPC status query. The no-plan case checks that the node stays on v0.23.0 across the boundary even with a misleading plan file and recovers after an interrupted metadata write.

Run the two-node rehearsal from the host using a local image. It starts a reference validator and an independent nonvalidator inside a network-isolated container. The follower catches up across the upgrade with Docker handling the restart. The test compares block, application and results hashes at 4,795,999, 4,796,000, 4,796,001 and 4,796,010. All rehearsals use synthetic state and ephemeral keys. Never mount an existing node volume.

```bash
bash tests/v024-catchup.test.sh structs/structsd:v0.24.0
```

Roll out a new image **before** the next on-chain upgrade height. Use a versioned tag (e.g. `structs/structsd:v0.24.0`) and pin its immutable digest. Check any local Compose override for an older digest. Recreate only the node service, preserve its chain volume and restart policy, then verify that the executing binary still matches the committed-height boundary and that blocks continue advancing.

## Cosmovisor environment knobs

| Variable | Default | Notes |
| --- | --- | --- |
| `DAEMON_NAME` | `structsd` | Must match the binary file name under `cosmovisor/*/bin/`. |
| `DAEMON_HOME` | `/root/.structs` | Same as `STRUCTS_PATH`; cosmovisor looks for `cosmovisor/` under this path. |
| `DAEMON_RESTART_AFTER_UPGRADE` | `true` | Required so the container does not exit after the upgrade swap. |
| `COSMOVISOR_CUSTOM_PREUPGRADE` | `check-upgrade-plan.sh` | The entrypoint runs any operator-supplied hook under `$DAEMON_HOME/cosmovisor/` after the mandatory checks pass. |
| `DAEMON_ALLOW_DOWNLOAD_BINARIES` | `false` | Image is hermetic; the upgrade binary is baked in. |
| `UNSAFE_SKIP_BACKUP` | `true` | Skips tarballing `data/` before upgrade. Set to `false` for an extra safety net (slow on a long-lived chain). Take a manual volume snapshot before upgrade heights regardless. |

## Adding a future upgrade

The repo has one source of truth for known upgrades — [`scripts/upgrades.conf.sh`](scripts/upgrades.conf.sh) — and one place that downloads the binary at build time (`Dockerfile`). When a governance proposal lands:

1. After verifying that the previous release activated at the expected height, move it to the historical list in [`scripts/upgrades.conf.sh`](scripts/upgrades.conf.sh) and set the new pending plan.
   ```bash
   GOVERNED_UPGRADE="v0.25.0:NEW_HEIGHT"
   UPGRADES=(
     "v0.16.0:385730"
     "v0.17.0:867678"
     "v0.18.0:1173255"
     "v0.19.0:1335904"
     "v0.20.0:1732284"
     "v0.21.0:2283000"
     "v0.22.0:3353000"
     "v0.23.0:3621500"
     "v0.24.0:4796000"
     "$GOVERNED_UPGRADE"
   )
   ```
2. Add one line to the upgrade `RUN` in the [`Dockerfile`](Dockerfile), using the sha256 from the governance proposal:
   ```
   # Normal case (release tag == on-chain plan name):
   /root/scripts/install-upgrade-binary.sh v0.25.0 0.25.0 <sha256>

   # When the plan-name binary ships under a different release tag (e.g. a hotfix),
   # pass the release tag as an optional 4th arg. Here the v0.19.0 plan binary
   # lives in the v0.19.1 GitHub release:
   /root/scripts/install-upgrade-binary.sh v0.19.0 0.19.1 <sha256> v0.19.1
   ```
   The first arg is the on-chain plan name (and the `cosmovisor/upgrades/<dir>`), the second is the version in the release filename, the third is the tarball sha256, and the optional fourth overrides the GitHub release tag (defaults to the plan name).
3. Rebuild and roll before the upgrade height. The reconciler picks the right binary based on chain state.

Binary staging, startup recovery and live plan validation all read `scripts/upgrades.conf.sh`. Compose only needs the new image reference.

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
