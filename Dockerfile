# syntax=docker/dockerfile:1

FROM debian:trixie-slim

ARG RUNNER_VERSION="2.339.1"
ARG RUNNER_SHA256_AMD64="54f810059f43463d2caf9d57fec2fc04fab8f57fd207c6d77be57ff7f07ba11f"
ARG RUNNER_SHA256_ARM64="e281e58381a03c67a5f4387b0323ac57c879e24872a46e14570b1ef0690f49d0"
ARG TARGETARCH

ENV DEBIAN_FRONTEND=noninteractive

# Upgrade base packages and install base tooling, official Docker CLI/Buildx/Compose, and GitHub CLI
RUN set -eux; \
    apt-get update; \
    apt-get upgrade -y --no-install-recommends; \
    apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        curl \
        git \
        jq \
        libatomic1 \
        openssh-client \
        openssl \
        shellcheck \
        tar \
        unzip \
        xz-utils \
        zstd; \
    install -m 0755 -d /etc/apt/keyrings; \
    curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc; \
    chmod a+r /etc/apt/keyrings/docker.asc; \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian trixie stable" \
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

# Create non-root runner user with unallocated high UID/GID 10001 to avoid host user collisions (e.g. 1000, 1001)
RUN set -eux; \
    groupadd --gid 10001 runner; \
    useradd --uid 10001 --gid 10001 --create-home --shell /bin/bash runner; \
    mkdir -p \
        /opt/runner/config \
        /opt/runner/hooks \
        /opt/hostedtoolcache \
        /cache/vp \
        /cache/uv/python \
        /cache/uv/tools \
        /cache/pip \
        /cache/go/mod \
        /cache/go/build \
        /cache/ansible/collections \
        /cache/xdg \
        /runner-work/.pnpm-store \
        /runner-work/.uv-cache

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
    /opt/runner/bin/installdependencies.sh; \
    rm -rf /var/lib/apt/lists/*; \
    chown -R 10001:10001 /opt/runner /opt/hostedtoolcache /cache /runner-work

ENV AGENT_TOOLSDIRECTORY=/opt/hostedtoolcache \
    RUNNER_TOOL_CACHE=/opt/hostedtoolcache \
    VP_HOME=/cache/vp \
    PNPM_STORE_DIR=/runner-work/.pnpm-store \
    npm_config_store_dir=/runner-work/.pnpm-store \
    UV_CACHE_DIR=/runner-work/.uv-cache \
    UV_PYTHON_INSTALL_DIR=/cache/uv/python \
    UV_TOOL_DIR=/cache/uv/tools \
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
