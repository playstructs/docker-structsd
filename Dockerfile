# Build historical binaries by default. An audited existing image may be reused
# by immutable digest to preserve those binaries without rebuilding them.
ARG HISTORICAL_IMAGE=historical

# Always build the reader from this checkout, including when the release
# reuses historical binaries. Run the integration tests on the build host.
FROM --platform=$BUILDPLATFORM golang:1.27.3-alpine@sha256:d530cf60723abf1ffae0cd16bb546b379ec0550d2f3815e5b16ed69dbc00fba4 AS height-builder
RUN apk add --no-cache bash coreutils jq
WORKDIR /src/tools/chain-height
COPY tools/chain-height/go.mod tools/chain-height/go.sum ./
RUN go mod download
COPY tools/chain-height/ ./
COPY scripts/ /src/scripts/
RUN CGO_ENABLED=0 go test -mod=readonly -count=1 ./... && \
    CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -mod=readonly -trimpath -o /structs-chain-height .

FROM ubuntu:24.04 AS historical

# Information
LABEL maintainer="Slow Ninja <info@slow.ninja>"

# Variables
ENV DEBIAN_FRONTEND=noninteractive \
    STRUCTS_PATH="/root/.structs" \
    STRUCTS_REACTOR_SHARE="/root/reactor_share" \
    STRUCTS_REACTOR_BACKUP="/root/reactor_backup" \
    STRUCTS_CHAIN_ID="structstestnet-111" \
    STRUCTS_NETWORK_VERSION="117b" \
    STRUCTS_MONIKER="UnknownGuild" \
    STRUCTSD_HOST="structsd" \
    STRUCTS_VALIDATOR_INITIAL_STAKING_AMOUNT="50000000" \
    STRUCTS_VALIDATOR_IDENTITY="UnknownDroid" \
    STRUCTS_GUILD_WEBSITE="https://playstructs.com" \
    STRUCTS_GUILD_CONTACT="UnknownDroidLeader" \
    STRUCTS_VALIDATOR_COMMISSION_RATE="0.1" \
    STRUCTS_VALIDATOR_MAX_RATE="0.2" \
    STRUCTS_VALIDATOR_MAX_CHANGE_RATE="0.01" \
    STRUCTS_VALIDATOR_MIN_SELF_DELEGATION="1" \
    STRUCTS_INDEXER_PG_CONNECTION="" \
    STRUCTSD_ARGUMENTS="--log_level info --minimum-gas-prices 0ualpha" \
    # Cosmovisor / upgrade settings
    STRUCTS_GENESIS_BRANCH="111b" \
    COSMOVISOR_VERSION="v1.7.0" \
    DAEMON_NAME="structsd" \
    DAEMON_HOME="/root/.structs" \
    DAEMON_RESTART_AFTER_UPGRADE="true" \
    DAEMON_ALLOW_DOWNLOAD_BINARIES="false" \
    UNSAFE_SKIP_BACKUP="true"

# Install packages
RUN apt-get update && \
    apt-get upgrade -y && \
    apt-get install -y \
        git \
        curl \
        ca-certificates \
        postgresql-client \
        jq \
        nano \
        && \
    rm -rf /var/lib/apt/lists/*

# Install Go 1.24.1
RUN curl -LO https://go.dev/dl/go1.24.1.linux-amd64.tar.gz && \
    tar -C /usr/local -xzf go1.24.1.linux-amd64.tar.gz && \
    rm go1.24.1.linux-amd64.tar.gz

ENV PATH="/usr/local/go/bin:/root/go/bin:${PATH}"

# Put this file into place so that the ignite command does not
# get stuck waiting for input
RUN mkdir /root/.ignite
COPY config/anon_identity.json /root/.ignite/anon_identity.json

# Install ignite
RUN curl -L -o ignite.tar.gz https://github.com/ignite/cli/releases/download/v28.8.2/ignite_28.8.2_linux_amd64.tar.gz && \
    tar -xzvf ignite.tar.gz && \
    mv ignite /usr/bin/

# Install cosmovisor (pinned to a release line that supports cosmos-sdk v0.53.x)
RUN go install cosmossdk.io/tools/cosmovisor/cmd/cosmovisor@${COSMOVISOR_VERSION} && \
    install -m 0755 /root/go/bin/cosmovisor /usr/local/bin/cosmovisor && \
    cosmovisor version || true

# Expose ports
EXPOSE 26656
EXPOSE 26657
EXPOSE 1317

# Build the genesis (pre-upgrade) binary from the requested branch.
# Cosmovisor runs this until height 385730 (v0.16.0), then 867678 (v0.17.0), then 1173255 (v0.18.0), then 1335904 (v0.19.0), then 1732284 (v0.20.0), then 2283000 (v0.21.0).
ARG STRUCTS_GENESIS_REVISION=4044d4678111c6ce6fa95016f94807f22bb51b99
RUN mkdir -p /opt/structs/cosmovisor/genesis/bin && \
    git clone https://github.com/playstructs/structsd.git -b ${STRUCTS_GENESIS_BRANCH} && \
    cd structsd && \
    git checkout --detach ${STRUCTS_GENESIS_REVISION} && \
    ignite chain build && \
    install -m 0755 /root/go/bin/structsd /opt/structs/cosmovisor/genesis/bin/structsd && \
    /opt/structs/cosmovisor/genesis/bin/structsd version || true

# Keep a stable `structsd` on PATH for utility scripts (reactor-create.sh,
# indexer-insert-genesis.sh, ad-hoc CLI calls). It points at the genesis
# binary; cosmovisor manages the live daemon separately.
RUN ln -sf /opt/structs/cosmovisor/genesis/bin/structsd /usr/bin/structsd

RUN mkdir -p $STRUCTS_PATH && \
    mkdir -p $STRUCTS_REACTOR_SHARE && \
    mkdir -p $STRUCTS_REACTOR_BACKUP && \
    mkdir -p /root/scripts && \
    mkdir -p /root/config

COPY scripts/ /root/scripts/
RUN chmod a+x /root/scripts/*

# Stage official upgrade binaries. SHA256s match the on-chain governance proposals.
RUN /root/scripts/install-upgrade-binary.sh v0.16.0 0.16.0 14a251a01fe51b76afd0896befdacff43873337a5e12c8673d6a30014a2a385f && \
    /root/scripts/install-upgrade-binary.sh v0.17.0 0.17.0 09208557818f4c4a646435472f35f33390fa91c807f4678f853cc804809d91a7 && \
    /root/scripts/install-upgrade-binary.sh v0.18.0 0.18.0 71192f8046f7418dcf840491a8e2d4e30968aa979c0fb2b314095686d412623b && \
    /root/scripts/install-upgrade-binary.sh v0.19.0 0.19.1 d76f06cbedeb1201f69206551e37789672160d7f4db70cacb5dcc32732a07b31 v0.19.1 && \
    /root/scripts/install-upgrade-binary.sh v0.20.0 0.20.0 0a4ff523c7efcf78bd65c7e739a6857ab558b00ee871ac09d91309fd992d6e8e && \
    /root/scripts/install-upgrade-binary.sh v0.21.0 0.21.0 829ef94b2dc0b36da4172c214fa8d671a6ab29e60d217c05c5478dccb1c7e0b0

COPY config/ /root/config/

FROM ${HISTORICAL_IMAGE} AS release
ARG HISTORICAL_IMAGE
RUN case "$HISTORICAL_IMAGE" in historical|*@sha256:*) ;; *) echo 'HISTORICAL_IMAGE must be an immutable digest' >&2; exit 1 ;; esac && \
    test "$(dpkg --print-architecture)" = amd64 && \
    test -x /usr/local/bin/cosmovisor && \
    test -x /opt/structs/cosmovisor/genesis/bin/structsd && \
    for plan in v0.16.0 v0.17.0 v0.18.0 v0.19.0 v0.20.0 v0.21.0; do \
        test -x "/opt/structs/cosmovisor/upgrades/$plan/bin/structsd" || exit 1; \
    done

COPY scripts/ /root/scripts/
# Ignite leaves a genesis copy ahead of /usr/bin on PATH. Follow the link
# managed by start.sh, including when building from an older image.
RUN chmod a+x /root/scripts/* && \
    ln -sf /usr/bin/structsd /root/go/bin/structsd && \
    /root/scripts/install-upgrade-binary.sh v0.22.0 0.22.0 321d001eb9dc75897271353043fe0914f6532f70a90232a67dc0213d0df4e135 && \
    /root/scripts/install-upgrade-binary.sh v0.23.0 0.23.0 0ca5e21910cbb8f3d84392acb1bd056dc302d8e11454cf7c13629b9c9ac54890 && \
    /root/scripts/install-upgrade-binary.sh v0.24.0 0.24.0 bd393e0c4836f79494fa7eadabe36123d4137113b684e34de52891f85ff24ddc

COPY --from=height-builder /structs-chain-height /usr/local/bin/structs-chain-height

ARG VCS_REF=unknown
LABEL org.opencontainers.image.version="0.24.0" \
    org.opencontainers.image.revision="${VCS_REF}" \
    org.opencontainers.image.source="https://github.com/playstructs/docker-structsd"

# The v0.24.0 binary is staged before H and selected for block 4796000.
CMD [ "bash", "/root/scripts/start.sh" ]
