# syntax=docker/dockerfile:1

FROM ubuntu:26.04@sha256:2431ef40ba297198424288808116592542a461063c4abe97e2bbe048582b8d49

ARG RUNNER_VERSION="2.338.2"
ARG RUNNER_SHA256_AMD64="baebf204307bac6193480852732f0aba2ae97b6c5597c244f4d5558390147c40"
ARG RUNNER_SHA256_ARM64="670adb2f268fe21dcbb58b3db0e0aa9d5b3bddfe2c651481336e561ff86de945"
ARG TARGETARCH

ENV DEBIAN_FRONTEND=noninteractive

# Install base tooling, official Docker CLI/Buildx/Compose, GitHub CLI, and mise
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        curl \
        git \
        jq \
        libatomic1 \
        openssh-client \
        openssl \
        tar \
        unzip \
        xz-utils \
        zstd; \
    install -m 0755 -d /etc/apt/keyrings; \
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc; \
    chmod a+r /etc/apt/keyrings/docker.asc; \
    UBUNTU_CODENAME="$(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}")"; \
    if ! curl -fsSI "https://download.docker.com/linux/ubuntu/dists/${UBUNTU_CODENAME}/Release" >/dev/null 2>&1; then \
        UBUNTU_CODENAME="noble"; \
    fi; \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${UBUNTU_CODENAME} stable" \
        > /etc/apt/sources.list.d/docker.list; \
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /etc/apt/keyrings/githubcli-archive-keyring.gpg; \
    chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg; \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list; \
    curl -fsSL https://mise.jdx.dev/gpg-key.pub -o /etc/apt/keyrings/mise-archive-keyring.asc; \
    chmod a+r /etc/apt/keyrings/mise-archive-keyring.asc; \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/mise-archive-keyring.asc] https://mise.jdx.dev/deb stable main" \
        > /etc/apt/sources.list.d/mise.list; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        docker-ce-cli \
        docker-buildx-plugin \
        docker-compose-plugin \
        gh \
        mise; \
    rm -rf /var/lib/apt/lists/*

# Create non-root runner user with unallocated high UID/GID 10001 to avoid host user collisions (e.g. 1000, 1001)
RUN set -eux; \
    groupadd --gid 10001 runner; \
    useradd --uid 10001 --gid 10001 --create-home --shell /bin/bash runner; \
    mkdir -p \
        /opt/runner/config \
        /opt/runner/hooks \
        /opt/hostedtoolcache \
        /opt/mise/config \
        /opt/mise/data \
        /opt/mise/state \
        /cache/mise \
        /cache/uv \
        /cache/pip \
        /cache/go/mod \
        /cache/go/build \
        /cache/ansible/collections \
        /cache/xdg \
        /runner-work/.pnpm-store

# Download, verify, and install GitHub Actions runner + runtime dependencies
RUN set -eux; \
    case "${TARGETARCH}" in \
        amd64) \
            RUNNER_ARCH="x64"; \
            EXPECTED_SHA256="${RUNNER_SHA256_AMD64}"; \
            ;; \
        arm64) \
            RUNNER_ARCH="arm64"; \
            EXPECTED_SHA256="${RUNNER_SHA256_ARM64}"; \
            ;; \
        *) \
            echo "Unsupported TARGETARCH: ${TARGETARCH}" >&2; \
            exit 1; \
            ;; \
    esac; \
    TARBALL="/tmp/actions-runner-linux-${RUNNER_ARCH}-${RUNNER_VERSION}.tar.gz"; \
    curl -fsSL -o "${TARBALL}" \
        "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-${RUNNER_ARCH}-${RUNNER_VERSION}.tar.gz"; \
    echo "${EXPECTED_SHA256}  ${TARBALL}" | sha256sum -c -; \
    tar -xzf "${TARBALL}" -C /opt/runner; \
    rm -f "${TARBALL}"; \
    if ! /opt/runner/bin/installdependencies.sh; then \
        echo "installdependencies.sh failed on Ubuntu 26.04; applying libicu compatibility fallback"; \
        apt-get update; \
        ICU_PKG="$(apt-cache search --names-only '^libicu[0-9]+$' | awk '{print $1}' | sort -V | tail -n1 || true)"; \
        LTTNG_PKG="$(apt-cache show liblttng-ust1t64 >/dev/null 2>&1 && echo liblttng-ust1t64 || echo liblttng-ust1)"; \
        apt-get install -y --no-install-recommends \
            "${ICU_PKG:-libicu-dev}" \
            libkrb5-3 \
            "${LTTNG_PKG}" \
            zlib1g; \
    fi; \
    rm -rf /var/lib/apt/lists/*; \
    chown -R 10001:10001 /opt/runner /opt/hostedtoolcache /opt/mise /cache /runner-work

ENV AGENT_TOOLSDIRECTORY=/opt/hostedtoolcache \
    RUNNER_TOOL_CACHE=/opt/hostedtoolcache \
    MISE_DATA_DIR=/opt/mise/data \
    MISE_CONFIG_DIR=/opt/mise/config \
    MISE_GLOBAL_CONFIG_FILE=/opt/mise/config/config.toml \
    MISE_STATE_DIR=/opt/mise/state \
    MISE_CACHE_DIR=/cache/mise \
    MISE_YES=1 \
    MISE_NOT_FOUND_AUTO_INSTALL=false \
    PNPM_STORE_DIR=/runner-work/.pnpm-store \
    npm_config_store_dir=/runner-work/.pnpm-store \
    UV_CACHE_DIR=/cache/uv \
    PIP_CACHE_DIR=/cache/pip \
    GOMODCACHE=/cache/go/mod \
    GOCACHE=/cache/go/build \
    ANSIBLE_COLLECTIONS_PATH=/cache/ansible/collections \
    XDG_CACHE_HOME=/cache/xdg \
    ACTIONS_RUNNER_HOOK_JOB_STARTED=/opt/runner/hooks/job-started.sh \
    ACTIONS_RUNNER_HOOK_JOB_COMPLETED=/opt/runner/hooks/job-completed.sh

COPY --chmod=0755 scripts/entrypoint.sh /opt/runner/entrypoint.sh
COPY --chmod=0755 scripts/init-tools.sh /opt/runner/init-tools.sh
COPY --chmod=0755 hooks/ /opt/runner/hooks/

USER runner
WORKDIR /opt/runner

ENTRYPOINT ["/opt/runner/entrypoint.sh"]
