# syntax=docker/dockerfile:1

FROM ubuntu:26.04@sha256:2431ef40ba297198424288808116592542a461063c4abe97e2bbe048582b8d49

ARG RUNNER_VERSION="2.338.2"
ARG RUNNER_SHA256_AMD64="baebf204307bac6193480852732f0aba2ae97b6c5597c244f4d5558390147c40"
ARG RUNNER_SHA256_ARM64="670adb2f268fe21dcbb58b3db0e0aa9d5b3bddfe2c651481336e561ff86de945"
ARG TARGETARCH

ENV DEBIAN_FRONTEND=noninteractive

# Install base tooling, official Docker CLI/Buildx/Compose, and GitHub CLI
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        curl \
        git \
        jq \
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
    apt-get update; \
    apt-get install -y --no-install-recommends \
        docker-ce-cli \
        docker-buildx-plugin \
        docker-compose-plugin \
        gh; \
    rm -rf /var/lib/apt/lists/*

# Create non-root runner user with UID/GID 1001 to avoid Ubuntu 26.04 default UID 1000 collision
RUN set -eux; \
    groupadd --gid 1001 runner; \
    useradd --uid 1001 --gid 1001 --create-home --shell /bin/bash runner; \
    mkdir -p \
        /opt/runner/config \
        /opt/runner/hooks \
        /opt/hostedtoolcache \
        /cache/pnpm-store \
        /cache/uv \
        /cache/pip \
        /cache/go/mod \
        /cache/go/build \
        /cache/ansible/collections \
        /cache/xdg \
        /runner-work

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
    chown -R 1001:1001 /opt/runner /opt/hostedtoolcache /cache /runner-work

ENV AGENT_TOOLSDIRECTORY=/opt/hostedtoolcache \
    RUNNER_TOOL_CACHE=/opt/hostedtoolcache \
    PNPM_STORE_DIR=/cache/pnpm-store \
    npm_config_store_dir=/cache/pnpm-store \
    UV_CACHE_DIR=/cache/uv \
    PIP_CACHE_DIR=/cache/pip \
    GOMODCACHE=/cache/go/mod \
    GOCACHE=/cache/go/build \
    ANSIBLE_COLLECTIONS_PATH=/cache/ansible/collections \
    XDG_CACHE_HOME=/cache/xdg \
    ACTIONS_RUNNER_HOOK_JOB_STARTED=/opt/runner/hooks/job-started.sh \
    ACTIONS_RUNNER_HOOK_JOB_COMPLETED=/opt/runner/hooks/job-completed.sh

COPY --chmod=0755 scripts/entrypoint.sh /opt/runner/entrypoint.sh
COPY --chmod=0755 hooks/ /opt/runner/hooks/

USER runner
WORKDIR /opt/runner

ENTRYPOINT ["/opt/runner/entrypoint.sh"]
