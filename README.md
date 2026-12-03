# Dockerized Self-Hosted GitHub Actions Runner

A hardened, multi-architecture (`linux/amd64` and `linux/arm64`) self-hosted GitHub Actions runner stack built on Ubuntu 26.04 and Docker-in-Docker (DinD).

## Features

- **Hardened Non-Root Execution**: Runners execute as UID/GID `1001` (`runner`) with `no-new-privileges:true` and `cap_drop: [ALL]`.
- **Isolated Docker-in-Docker (DinD)**: Jobs run Docker builds and containers against an isolated `docker:29-dind` sidecar over TLS (`DOCKER_TLS_VERIFY=1`) instead of mounting the host Docker socket.
- **Ephemeral & Persistent Modes**:
  - `ephemeral` (default): Registers for a single job, exits cleanly, and restarts via Docker Compose for a fresh environment on every run.
  - `persistent`: Stores `.runner` and `.credentials` in per-repository named volumes (`RUNNER_CONFIG_DIR`) so containers can restart without storing a long-lived PAT.
- **Flexible Authentication**: Supports a GitHub App (`GH_APP_*` with `openssl` RS256 JWT minting), a fine-grained GitHub PAT (`GITHUB_PAT`), or one-shot `REGISTRATION_TOKEN` registration via local `gh` CLI.
- **Persistent Shared Caches**: Pre-configured named volumes for `AGENT_TOOLSDIRECTORY` / `RUNNER_TOOL_CACHE` (`/opt/hostedtoolcache`) and package caches (`/cache` for pnpm, uv, pip, Go, Ansible, and XDG).
- **Automatic Workspace Cleanup**: Job hooks (`hooks/job-started.sh`, `hooks/job-completed.sh`) prepare cache directories before each job and clean `$GITHUB_WORKSPACE` after completion while keeping shared caches intact.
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

| Method | Required Variables | Best For |
| :--- | :--- | :--- |
| **GitHub App** | `GH_APP_ID`, `GH_APP_INSTALLATION_ID`, `GH_APP_PRIVATE_KEY_PATH` (and optional `GH_APP_PRIVATE_KEY_HOST_PATH`) | Ephemeral fleets with short-lived installation tokens |
| **Personal Access Token** | `GITHUB_PAT` (fine-grained token with **Administration: Read and write** on target repos) | Quick ephemeral setup |
| **One-shot Registration (`gh` CLI)** | Authenticated `gh` CLI on host + `RUNNER_MODE=persistent` | Persistent runners with zero credentials in container env |

## Management Scripts

Native Bash (`*.sh`) and Windows PowerShell (`*.ps1`) scripts are provided with identical commands and flags.

### `scripts/setup-repos.sh` / `scripts/setup-repos.ps1`

Manages per-repository Compose service generation and lifecycle from `.env`:

```bash
./scripts/setup-repos.sh sync        # Generate docker-compose.repos.yml and validate config
./scripts/setup-repos.sh up          # Start dind, init-volumes, and all repo runners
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

## Architecture Overview

- `init-volumes`: One-shot root container (`restart: "no"`) that initializes shared named volumes (`runner-toolcache`, `runner-pkgcache`, `runner-work`) with ownership `1001:1001` before runner containers start.
- `dind`: Privileged `docker:29-dind` container listening on `tcp://dind:2376` with TLS certificates shared read-only to runners via `dind-certs` and sharing `runner-work` so Docker build contexts and bind mounts resolve consistently.
- `runner-*`: Unprivileged runner containers (`no-new-privileges:true`, `cap_drop: [ALL]`) connected over the `runner-net` bridge network.

## License

[MIT](LICENSE)
