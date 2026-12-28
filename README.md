# Dockerized Self-Hosted GitHub Actions Runner

A hardened, multi-architecture (`linux/amd64` and `linux/arm64`) self-hosted GitHub Actions runner stack built on Debian 13 (`debian:trixie-slim`) and Docker-in-Docker (DinD).

## Features

- **Hardened Non-Root Execution**: Runners execute as UID/GID `10001` (`runner`) with `no-new-privileges:true`, `cap_drop: [ALL]`, and configurable `mem_limit` / `pids_limit` guardrails, avoiding collisions with common host UIDs (`1000`, `1001`).
- **Dynamic Runtime Provisioning (`mise` + `init-tools`)**: Keeps the GHCR image slim while provisioning `.env`-configured runtimes (`RUNNER_TOOLS`, defaulting to `node@24`) into a shared persistent `runner-mise` volume before runners start.
- **Isolated Docker-in-Docker (DinD)**: Jobs run Docker builds and containers against an isolated `docker:29-dind` sidecar over TLS (`DOCKER_TLS_VERIFY=1`) instead of mounting the host Docker socket, with configurable memory/PID limits and an optional `docker:29-dind-rootless` Compose override.
- **Ephemeral & Persistent Modes**:
  - `ephemeral` (default): Registers for a single job, exits cleanly, and restarts via Docker Compose for a fresh environment on every run.
  - `persistent`: Stores `.runner` and `.credentials` in per-repository named volumes (`RUNNER_CONFIG_DIR`) so containers can restart without storing a long-lived PAT.
- **Recommended GitHub App Authentication**: Prefers short-lived GitHub App installation tokens (`GH_APP_*` with `openssl` RS256 JWT minting) paired with `RUNNER_MODE=ephemeral`, with fine-grained `GITHUB_PAT` or one-shot `REGISTRATION_TOKEN` registration via local `gh` CLI as fallbacks.
- **Persistent Shared Caches**: Pre-configured named volumes for `AGENT_TOOLSDIRECTORY` / `RUNNER_TOOL_CACHE` (`/opt/hostedtoolcache`), `mise` runtimes (`/opt/mise`), package caches (`/cache` for mise downloads, uv, pip, Go, Ansible, and XDG), and same-mount `pnpm` hardlink store (`/runner-work/.pnpm-store`).
- **Automatic Workspace Cleanup & DinD Garbage Collection**: Job hooks (`hooks/job-started.sh`, `hooks/job-completed.sh`) prepare cache directories before each job, clean `$GITHUB_WORKSPACE` after completion, and run lock-guarded, throttled DinD pruning while keeping shared package and toolchain caches intact.
- **Automated CI/CD & Maintenance**: Multi-arch GHCR builds (`ubuntu-26.04` and `ubuntu-26.04-arm`), daily `actions/runner` version-bump PRs, and weekly Dependabot updates.

## Prerequisites

- Docker Engine & Docker Compose v2 (or Docker Desktop on Windows/macOS)
- GitHub CLI (`gh`) on the host if using `setup-repos` `register`/`deregister` or `toggle-runner`
- Linux/macOS/Git Bash (`bash`) or Windows PowerShell 5.1+ / PowerShell 7+ (`pwsh`)

## Quick Start (Multi-Repository)

1. Copy the example environment file and configure your repositories and credentials:

   - **Linux / macOS / Git Bash**:

     ```bash
     cp .env.example .env
     ```

   - **Windows (PowerShell)**:

     ```powershell
     Copy-Item .env.example .env
     ```

2. Edit `.env` and set `REPOS` (for example `REPOS="your-org/service-api your-org/web-frontend"`), `RUNNER_MODE`, and your authentication settings (or `RUNNER_BUILD_LOCAL=true` to build locally).

3. Generate and validate `docker-compose.repos.yml`:

   - **Linux / macOS / Git Bash**: `./scripts/setup-repos.sh sync`
   - **Windows (PowerShell)**: `.\scripts\setup-repos.ps1 sync`

4. Start the stack:

   - **Ephemeral mode (`RUNNER_MODE=ephemeral`)**:

     ```bash
     ./scripts/setup-repos.sh up          # Linux / macOS / Git Bash
     .\scripts\setup-repos.ps1 up         # Windows (PowerShell)
     ```

   - **Persistent mode (`RUNNER_MODE=persistent`)** using local `gh` CLI (no PAT stored in runner containers):

     ```bash
     ./scripts/setup-repos.sh register    # or: .\scripts\setup-repos.ps1 register
     ./scripts/setup-repos.sh up          # or: .\scripts\setup-repos.ps1 up
     ```

5. Check runner and container status:

   ```bash
   ./scripts/setup-repos.sh status        # or: .\scripts\setup-repos.ps1 status
   ```

## Authentication Options

> **Recommended default**: Use a **GitHub App** (`GH_APP_*`) with **`RUNNER_MODE=ephemeral`**. Unlike personal access tokens, GitHub App installation tokens expire after 1 hour, are minted on demand per registration/removal, are not tied to an individual user account, and can be scoped to specific repositories. When both `GH_APP_*` and `GITHUB_PAT` are configured, `scripts/entrypoint.sh` prefers GitHub App authentication.

| Method | Required Variables | Best For |
| :--- | :--- | :--- |
| **GitHub App (Recommended)** | `GH_APP_ID`, `GH_APP_INSTALLATION_ID`, `GH_APP_PRIVATE_KEY_PATH` (plus `GH_APP_PRIVATE_KEY_HOST_PATH` for multi-repo) | Production and shared ephemeral fleets with short-lived, least-privilege installation tokens |
| **Fine-grained PAT (Fallback)** | `GITHUB_PAT` (fine-grained token with **Administration: Read and write** on target repos) | Quick local testing or temporary ephemeral setup |
| **One-shot Registration (`gh` CLI)** | Authenticated `gh` CLI on host + `RUNNER_MODE=persistent` | Persistent runners with zero credentials in container env |

### Minimal GitHub App Permissions

Create a dedicated GitHub App with **no webhooks** and only the permission matching your runner scope:

| Runner Scope | Required GitHub App Permission | Notes |
| :--- | :--- | :--- |
| **Repository runners** (`REPOS` / `GITHUB_REPO`) | **Repository permissions -> Administration: Read and write** | GitHub automatically grants **Metadata: Read-only**; install the App only on the target repositories |
| **Organization runners** (`GITHUB_ORG`) | **Organization permissions -> Self-hosted runners: Read and write** | No repository permissions required for org-level registration |

### Mounting the GitHub App Private Key (`.pem`)

1. Ensure the `.pem` file on the host is readable by container UID/GID `10001`:

   ```bash
   sudo chown 10001:10001 /path/to/github-app.pem
   sudo chmod 0400 /path/to/github-app.pem
   ```

   *(Alternatively, `sudo chgrp 10001 /path/to/github-app.pem && sudo chmod 0440 /path/to/github-app.pem`.)*

2. Configure mounting based on your deployment mode:
   - **Multi-repository (`setup-repos.sh` / `setup-repos.ps1`)**: Set `GH_APP_ID`, `GH_APP_INSTALLATION_ID`, `GH_APP_PRIVATE_KEY_PATH=/run/secrets/github-app.pem`, and `GH_APP_PRIVATE_KEY_HOST_PATH=/path/to/github-app.pem` in `.env` with `RUNNER_MODE=ephemeral`. `setup-repos` automatically mounts the host `.pem` read-only into every generated runner container.
   - **Single-repository (`--profile single`)**: Mount the `.pem` read-only at `/run/secrets/github-app.pem` via a local Compose override (for example `docker-compose.override.yml` using `volumes:` or Compose `secrets:`) so the key is never committed to git.

## Management Scripts

Native Bash (`*.sh`) and Windows PowerShell (`*.ps1`) scripts are provided with identical commands and flags.

### `scripts/setup-repos.sh` / `scripts/setup-repos.ps1`

Manages per-repository Compose service generation and lifecycle from `.env`:

```bash
./scripts/setup-repos.sh sync        # Generate docker-compose.repos.yml and validate config
./scripts/setup-repos.sh up          # Start dind, init-volumes, init-tools, and all repo runners
./scripts/setup-repos.sh down        # Stop and remove Compose services
./scripts/setup-repos.sh register    # Idempotently register persistent runners via gh CLI
./scripts/setup-repos.sh deregister  # Remove runners from GitHub and clear local registration
./scripts/setup-repos.sh status      # Show Compose containers and GitHub runner status
```

On Windows PowerShell, invoke `.\scripts\setup-repos.ps1 <command>` (supports `--env-file PATH` / `-EnvFile PATH`).

### `scripts/toggle-runner.sh` / `scripts/toggle-runner.ps1`

Toggles a repository Actions variable (`USE_SELF_HOSTED_RUNNER`) across all configured repositories via `gh`, allowing workflows to switch seamlessly between self-hosted and GitHub-hosted runners:

```bash
./scripts/toggle-runner.sh on       # Set USE_SELF_HOSTED_RUNNER=true on all REPOS
./scripts/toggle-runner.sh off      # Set USE_SELF_HOSTED_RUNNER=false on all REPOS
./scripts/toggle-runner.sh status   # Show variable state and online runner counts
```

On Windows PowerShell, invoke `.\scripts\toggle-runner.ps1 <on|off|status>`.

You can also target specific repositories directly on the command line:

```bash
./scripts/toggle-runner.sh on your-org/service-api
.\scripts\toggle-runner.ps1 on your-org/service-api
```

In your repository workflows, use a conditional `runs-on` expression:

```yaml
runs-on: ${{ fromJSON(vars.USE_SELF_HOSTED_RUNNER == 'true' && '["self-hosted", "linux"]' || '"ubuntu-26.04"') }}
```

## Single-Repository / Organization Mode

If you only need a single runner without `setup-repos.sh`, set `GITHUB_REPO` (or `GITHUB_ORG`) and your auth variables in `.env`, then start the `single` Compose profile:

```bash
docker compose --profile single up -d
```

## Dynamic Runtime Provisioning (`mise` + `init-tools`)

Instead of baking heavy language toolchains into the GHCR image, `mise` is installed in the minimal image and managed via a one-shot `init-tools` service:

- Configure `RUNNER_TOOLS` in `.env` using space- or comma-separated `mise` tool specs (default: `RUNNER_TOOLS="node@24"`):
  ```env
  RUNNER_TOOLS="node@24"
  # Example with additional runtimes:
  # RUNNER_TOOLS="node@24 java@temurin-25 uv@latest go@1.25"
  # Disable preinstalled runtimes:
  # RUNNER_TOOLS=""
  ```
- Set `RUNNER_TOOLS_UPGRADE=true` if you want `init-tools` to upgrade already-installed versions on stack startup.
- `init-tools` runs once before runner containers start, provisions tools into the shared `runner-mise` volume (`/opt/mise`), caches downloads in `runner-pkgcache` (`/cache/mise`), and writes `/opt/mise/env.sh` with direct binary `PATH` entries (`mise bin-paths`) and tool environment variables (`mise env --json`).
- `scripts/entrypoint.sh` sources `/opt/mise/env.sh` before starting the runner, so jobs see those runtimes immediately without shim overhead. Workflow actions such as `actions/setup-node` or `actions/setup-java` prepend `$GITHUB_PATH` and still override cleanly when a workflow requests a different version.
- Jobs can also invoke `mise` on demand (e.g., `mise install` or `mise exec`) with downloads cached in `/cache/mise`.

## `pnpm` Store Mount Layout

`PNPM_STORE_DIR` and `npm_config_store_dir` are set to `/runner-work/.pnpm-store` (on the same `runner-work` volume as job workspaces) so `pnpm` can hardlink packages instead of falling back to cross-device copies or creating per-workspace stores. `hooks/job-completed.sh` preserves `/runner-work/.pnpm-store` when cleaning `$GITHUB_WORKSPACE`.

## Upgrading from UID `1001` to `10001`

- `init-volumes` automatically detects files with non-`10001` ownership across `runner-toolcache`, `runner-mise`, `runner-pkgcache`, `runner-work`, and (when generated in `persistent` mode) all per-repo `runner-config-*` volumes, and runs `chown -h 10001:10001` before `init-tools` or runner containers start.
- **Host-mounted GitHub App `.pem` key**: If you mount `GH_APP_PRIVATE_KEY_HOST_PATH` read-only from the host, update its host permissions so UID/GID `10001` inside the container can read it (for example, `sudo chown 10001:10001 /path/to/github-app.pem && sudo chmod 0400 /path/to/github-app.pem`, or `sudo chgrp 10001 /path/to/github-app.pem && sudo chmod 0440 /path/to/github-app.pem`).

## Container Resource Limits

To protect the Docker host from runaway CI builds, memory leaks, or fork bombs, `docker-compose.yml` and generated `docker-compose.repos.yml` services enforce configurable `mem_limit` and `pids_limit` values via `.env`:

| Variable | Default | Applies To | Notes |
| :--- | :--- | :--- | :--- |
| `RUNNER_MEM_LIMIT` | `4g` | `runner` and every `runner-<slug>` | Per-runner container memory limit |
| `RUNNER_PIDS_LIMIT` | `512` | `runner` and every `runner-<slug>` | Per-runner PID ceiling (runner agent + job shell processes) |
| `DIND_MEM_LIMIT` | `8g` | `dind` | Shared across `dockerd`, `containerd`, BuildKit, and all nested build/test containers |
| `DIND_PIDS_LIMIT` | `2048` | `dind` | Shared PID ceiling for the DinD daemon and all concurrent inner containers |

Increase `DIND_MEM_LIMIT` / `DIND_PIDS_LIMIT` when running heavy parallel Docker builds across multiple repository runners, or lower them on smaller hosts.

## DinD Garbage Collection (`hooks/job-completed.sh`)

After each job finishes, `hooks/job-completed.sh` cleans `$GITHUB_WORKSPACE` and runs a throttled, non-blocking `flock`-guarded (`/cache/.docker-gc.lock`) DinD garbage collection pass (at most once per `DIND_GC_INTERVAL_SECONDS`, stamped in `/cache/.last-docker-gc`):

1. `docker container prune -f --filter "until=${DIND_GC_CONTAINER_UNTIL}"` — Reaps exited containers from crashed/canceled jobs (including abandoned Buildx builder containers) without touching active jobs.
2. `docker volume prune -f` — Reclaims orphaned anonymous volumes only (never passes `--all` / `-a`, so named volumes stay intact).
3. `docker image prune -af --filter "until=${DIND_GC_IMAGE_UNTIL}"` — Reclaims unused old tagged and dangling images while keeping recently pulled/built images warm.
4. `docker builder prune -f --keep-storage="${DIND_GC_BUILDER_KEEP_STORAGE}"` — Caps BuildKit build cache storage.

Shared package and toolchain caches (`/cache/*`, `/runner-work/.pnpm-store`, `/opt/hostedtoolcache`, and `/opt/mise`) are never pruned.

| Variable | Default | Description |
| :--- | :--- | :--- |
| `DIND_GC_INTERVAL_SECONDS` | `86400` | Minimum interval in seconds between DinD GC runs (default: 24 hours) |
| `DIND_GC_CONTAINER_UNTIL` | `24h` | Minimum age for pruning exited DinD containers |
| `DIND_GC_IMAGE_UNTIL` | `336h` | Minimum age for pruning unused DinD images (default: 14 days) |
| `DIND_GC_BUILDER_KEEP_STORAGE` | `10GB` | BuildKit cache storage target preserved during builder pruning |

## Rootless DinD (`docker:29-dind-rootless`)

An optional Compose override ([docker-compose.rootless-dind.yml](docker-compose.rootless-dind.yml)) is provided for CI workloads that do not require privileged inner containers or host UID-matched workspace bind mounts.

### Enabling Rootless DinD

- **Multi-repository**: Set `DIND_ROOTLESS=true` in `.env` and run `./scripts/setup-repos.sh up` (or `.\scripts\setup-repos.ps1 up`).
- **Single-repository**: Include the override file explicitly:

  ```bash
  docker compose -f docker-compose.yml -f docker-compose.rootless-dind.yml --profile single up -d
  ```

### Security Model & Compatibility Trade-offs

`docker:29-dind-rootless` runs `dockerd` inside an unprivileged user namespace (`rootless` UID `1000`, subordinate IDs `100000:65536`), so `root` inside nested CI containers is mapped to an unprivileged UID rather than host UID `0`. Keep the following trade-offs in mind when deciding between `docker:29-dind` (default) and `docker:29-dind-rootless`:

1. **Outer `privileged: true` is still required portably**: Upstream `docker-library/docker` notes that running `docker:29-dind-rootless` still requires `privileged: true` on the outer `dind` container across standard hosts (alternatives require host-specific `seccomp=unconfined`, `apparmor=unconfined`, unmasked `/proc`/`/sys`, and `/dev/net/tun`, and `no-new-privileges` breaks `newuidmap`/`rootlesskit`). `dind-rootless` provides defense-in-depth for nested container escapes rather than removing `privileged: true` on the outer sidecar.
2. **User namespaces & workspace bind-mount UID mismatch**: The host kernel must permit unprivileged user namespaces (check `kernel.unprivileged_userns_clone` and Ubuntu 24.04+/26.04 AppArmor userns restrictions). Runner containers write `/runner-work` files as UID/GID `10001`, which lies outside `dind-rootless`'s mapped range (`1000` -> `0`, `100000-165535` -> `1-65535`). Standard `docker build` commands stream build contexts over mTLS `tcp://dind:2376` and work normally, but inner containers running `docker run -v "$GITHUB_WORKSPACE:/app"` cannot write to `10001`-owned workspace bind mounts or read `0600` workspace files (`EACCES`).
3. **TLS `/certs` volume ownership & daemon storage**: A fresh `dind-certs` volume works out-of-the-box over mTLS (`tcp://dind:2376`) because `/certs` and `/certs/client` are `1777` and `dockerd-entrypoint.sh` sets `/certs/client/key.pem` to `0644` (readable by runner UID `10001`). However, switching an **existing** stack between root `dind` and `dind-rootless` leaves incompatible file ownership in `dind-certs` — remove and recreate `dind-certs` (`docker compose down` then `docker volume rm <project>_dind-certs`) when switching modes. Rootless daemon storage uses a separate `dind-rootless-storage` volume mounted at `/home/rootless/.local/share/docker`.
4. **BuildKit / `overlayfs` & networking performance**: Native rootless `overlay2` requires Linux kernel `>= 5.11` and a compatible backing filesystem; otherwise `dockerd` falls back to slower `fuse-overlayfs` or `vfs` storage drivers. Inner container networking also traverses `slirp4netns` user-space NAT rather than direct kernel bridge/veth forwarding.
5. **Multi-arch builds & privileged inner containers**: `docker/setup-qemu-action` (`tonistiigi/binfmt`) cannot register `binfmt_misc` handlers from inside a user namespace (multi-arch emulation only works if `binfmt_misc` handlers are already installed on the Docker host). Workloads requiring `--privileged` inner containers (e.g., KinD, k3s, or nested FUSE mounts) are not supported.

## Architecture Overview

- `init-volumes`: One-shot root container (`restart: "no"`) that initializes shared named volumes (`runner-toolcache`, `runner-mise`, `runner-pkgcache`, `runner-work`, plus `runner-config-*` in persistent mode) with ownership `10001:10001` before `init-tools` and runner containers start.
- `init-tools`: One-shot unprivileged container (`10001:10001`, `no-new-privileges:true`, `cap_drop: [ALL]`) that runs `/opt/runner/init-tools.sh` to provision `RUNNER_TOOLS` into `runner-mise` and generate `/opt/mise/env.sh`.
- `dind`: Resource-limited (`DIND_MEM_LIMIT`, `DIND_PIDS_LIMIT`) `docker:29-dind` container (or optional `docker:29-dind-rootless` via `docker-compose.rootless-dind.yml`) listening on `tcp://dind:2376` with TLS certificates shared read-only to runners via `dind-certs` and sharing `runner-work` so Docker build contexts and bind mounts resolve consistently.
- `runner-*`: Unprivileged, resource-limited (`RUNNER_MEM_LIMIT`, `RUNNER_PIDS_LIMIT`) runner containers (`10001:10001`, `no-new-privileges:true`, `cap_drop: [ALL]`) connected over the `runner-net` bridge network.

## License

[MIT](LICENSE)
