Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot = Split-Path -Parent $ScriptDir
$EnvFile = if ($env:ENV_FILE) { $env:ENV_FILE } else { Join-Path $RepoRoot '.env' }
$BaseCompose = Join-Path $RepoRoot 'docker-compose.yml'
$RootlessCompose = Join-Path $RepoRoot 'docker-compose.rootless-dind.yml'
$ReposCompose = Join-Path $RepoRoot 'docker-compose.repos.yml'

function Show-Usage {
    @'
Usage: .\scripts\setup-repos.ps1 [--env-file PATH] <command>

Commands:
  sync        Generate docker-compose.repos.yml from .env and validate Compose config
  up          Sync and start DinD, init-volumes, init-tools, and all configured repo runners
  down        Stop and remove all Compose services
  register    Register persistent runners via local gh CLI (idempotent)
  deregister  Remove runner registrations via gh CLI and stop services
  status      Show container state and GitHub API runner status per repository
'@
}

function Write-Log {
    param([string]$Message)
    Write-Output "[setup-repos] $Message"
}

function Write-Err {
    param([string]$Message)
    [Console]::Error.WriteLine("[setup-repos] ERROR: $Message")
}

function Get-EnvOrDefault {
    param(
        [string]$Name,
        [string]$DefaultValue = ''
    )
    $val = [Environment]::GetEnvironmentVariable($Name, 'Process')
    if ([string]::IsNullOrEmpty($val)) {
        return $DefaultValue
    }
    return $val
}

function Import-EnvFile {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Write-Err "Environment file not found: $Path"
        Write-Err "Copy .env.example to .env and configure REPOS before running."
        exit 1
    }

    $lines = [System.IO.File]::ReadAllLines($Path, [System.Text.UTF8Encoding]::new($false))
    foreach ($rawLine in $lines) {
        $line = $rawLine.TrimEnd("`r")
        if ([string]::IsNullOrWhiteSpace($line) -or $line -match '^\s*#') {
            continue
        }
        if ($line -match '^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$') {
            $key = $Matches[1]
            $val = $Matches[2].TrimStart()
            if ($val -match '^"(.*)"$') {
                $val = $Matches[1]
            } elseif ($val -match "^'(.*)'$") {
                $val = $Matches[1]
            }
            if ($null -eq [Environment]::GetEnvironmentVariable($key, 'Process')) {
                [Environment]::SetEnvironmentVariable($key, $val, 'Process')
            }
        }
    }
}

function Get-TargetRepos {
    $raw = Get-EnvOrDefault -Name 'REPOS'
    $normalized = $raw -replace ',', ' '
    $repos = New-Object System.Collections.Generic.List[string]

    foreach ($token in ($normalized -split '\s+')) {
        $item = $token.Trim()
        if ([string]::IsNullOrEmpty($item)) {
            continue
        }
        if ($item -notmatch '^[^/\s]+/[^/\s]+$') {
            Write-Err "Invalid repository format '$item'. Expected 'owner/repo'."
            exit 1
        }
        $repos.Add($item)
    }

    if ($repos.Count -eq 0) {
        Write-Err "REPOS is empty in $EnvFile. Add one or more 'owner/repo' entries."
        exit 1
    }

    return $repos.ToArray()
}

function ConvertTo-RepoSlug {
    param([string]$Repo)
    $slug = $Repo.ToLowerInvariant()
    $slug = $slug -replace '[^a-z0-9-]+', '-'
    $slug = $slug -replace '^-+', ''
    $slug = $slug -replace '-+$', ''
    $slug = $slug -replace '-+', '-'
    return $slug
}

function Get-ComposeBaseArgs {
    $dindRootless = Get-EnvOrDefault -Name 'DIND_ROOTLESS' -DefaultValue 'false'
    if ($dindRootless -ne 'true' -and $dindRootless -ne 'false') {
        Write-Err "Invalid DIND_ROOTLESS='$dindRootless'. Must be 'true' or 'false'."
        exit 1
    }

    $composeArgs = New-Object System.Collections.Generic.List[string]
    $composeArgs.Add('compose')
    $composeArgs.Add('--env-file')
    $composeArgs.Add($EnvFile)
    $composeArgs.Add('-f')
    $composeArgs.Add($BaseCompose)
    if ($dindRootless -eq 'true') {
        if (-not (Test-Path -LiteralPath $RootlessCompose -PathType Leaf)) {
            Write-Err "Rootless DinD override file not found: $RootlessCompose"
            exit 1
        }
        $composeArgs.Add('-f')
        $composeArgs.Add($RootlessCompose)
    }
    if (Test-Path -LiteralPath $ReposCompose -PathType Leaf) {
        $composeArgs.Add('-f')
        $composeArgs.Add($ReposCompose)
    }
    return $composeArgs.ToArray()
}

function Invoke-Compose {
    param([string[]]$CommandArgs)
    $allArgs = @(Get-ComposeBaseArgs) + $CommandArgs
    & docker @allArgs
}

function Write-ReposComposeFile {
    param([string[]]$Repos)

    $runnerMode = Get-EnvOrDefault -Name 'RUNNER_MODE' -DefaultValue 'ephemeral'
    $runnerPrefix = Get-EnvOrDefault -Name 'RUNNER_NAME_PREFIX' -DefaultValue 'runner'
    $runnerImage = Get-EnvOrDefault -Name 'RUNNER_IMAGE' -DefaultValue 'ghcr.io/your-org/github-actions-runner:latest'
    $buildLocal = Get-EnvOrDefault -Name 'RUNNER_BUILD_LOCAL' -DefaultValue 'false'
    $appKeyHostPath = Get-EnvOrDefault -Name 'GH_APP_PRIVATE_KEY_HOST_PATH'

    if ($runnerMode -ne 'ephemeral' -and $runnerMode -ne 'persistent') {
        Write-Err "Invalid RUNNER_MODE='$runnerMode'. Must be 'ephemeral' or 'persistent'."
        exit 1
    }

    if ($buildLocal -eq 'true' -and $runnerImage -eq 'ghcr.io/your-org/github-actions-runner:latest') {
        $imageExpr = 'github-actions-runner:local'
    } else {
        $imageExpr = '${RUNNER_IMAGE:-' + $runnerImage + '}'
    }

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# Auto-generated by scripts/setup-repos.ps1 -- do not edit manually.')
    $lines.Add('# Regenerate with: .\scripts\setup-repos.ps1 sync')
    $lines.Add('')
    $lines.Add('x-repo-runner-base: &repo-runner-base')
    $lines.Add("  image: $imageExpr")
    if ($buildLocal -eq 'true') {
        $lines.Add('  build:')
        $lines.Add('    context: .')
    }
    $lines.Add('  restart: unless-stopped')
    $lines.Add('  user: "10001:10001"')
    $lines.Add('  stop_grace_period: 30s')
    $lines.Add('  mem_limit: ${RUNNER_MEM_LIMIT:-4g}')
    $lines.Add('  pids_limit: ${RUNNER_PIDS_LIMIT:-512}')
    $lines.Add('  security_opt:')
    $lines.Add('    - no-new-privileges:true')
    $lines.Add('  cap_drop:')
    $lines.Add('    - ALL')
    $lines.Add('  depends_on:')
    $lines.Add('    dind:')
    $lines.Add('      condition: service_healthy')
    $lines.Add('    init-volumes:')
    $lines.Add('      condition: service_completed_successfully')
    $lines.Add('    init-tools:')
    $lines.Add('      condition: service_completed_successfully')
    $lines.Add('  volumes:')
    $lines.Add('    - dind-certs:/certs:ro')
    $lines.Add('    - runner-toolcache:/opt/hostedtoolcache')
    $lines.Add('    - runner-mise:/opt/mise')
    $lines.Add('    - runner-pkgcache:/cache')
    $lines.Add('    - runner-work:/runner-work')
    $lines.Add('  networks:')
    $lines.Add('    - runner-net')
    $lines.Add('')
    $lines.Add('services:')

    if ($runnerMode -eq 'persistent' -or $buildLocal -eq 'true') {
        $lines.Add('  init-volumes:')
        if ($buildLocal -eq 'true') {
            $lines.Add("    image: $imageExpr")
            $lines.Add('    build:')
            $lines.Add('      context: .')
        }
        if ($runnerMode -eq 'persistent') {
            $lines.Add('    volumes:')
            foreach ($repo in $Repos) {
                $slug = ConvertTo-RepoSlug -Repo $repo
                $lines.Add("      - runner-config-${slug}:/runner-configs/${slug}")
            }
        }
    }

    if ($buildLocal -eq 'true') {
        $lines.Add('  init-tools:')
        $lines.Add("    image: $imageExpr")
        $lines.Add('    build:')
        $lines.Add('      context: .')
    }

    foreach ($repo in $Repos) {
        $slug = ConvertTo-RepoSlug -Repo $repo
        $serviceName = "runner-$slug"
        $runnerName = "$runnerPrefix-$slug"

        $lines.Add("  ${serviceName}:")
        $lines.Add('    <<: *repo-runner-base')
        $lines.Add('    environment:')
        $lines.Add('      DOCKER_HOST: tcp://dind:2376')
        $lines.Add('      DOCKER_TLS_VERIFY: "1"')
        $lines.Add('      DOCKER_CERT_PATH: /certs/client')
        $lines.Add('      DIND_GC_INTERVAL_SECONDS: "${DIND_GC_INTERVAL_SECONDS:-86400}"')
        $lines.Add('      DIND_GC_CONTAINER_UNTIL: "${DIND_GC_CONTAINER_UNTIL:-24h}"')
        $lines.Add('      DIND_GC_IMAGE_UNTIL: "${DIND_GC_IMAGE_UNTIL:-336h}"')
        $lines.Add('      DIND_GC_BUILDER_KEEP_STORAGE: "${DIND_GC_BUILDER_KEEP_STORAGE:-10GB}"')
        $lines.Add("      GITHUB_REPO: `"$repo`"")
        $lines.Add("      RUNNER_NAME: `"$runnerName`"")
        $lines.Add("      RUNNER_MODE: `"$runnerMode`"")
        $lines.Add('      RUNNER_LABELS: "${RUNNER_LABELS:-}"')
        $lines.Add('      RUNNER_GROUP: "${RUNNER_GROUP:-}"')
        $lines.Add('      RUNNER_TOOLS: "${RUNNER_TOOLS-node@24}"')
        $lines.Add("      RUNNER_WORKDIR: `"/runner-work/$slug`"")
        $lines.Add('      RUNNER_CONFIG_DIR: "/opt/runner/config"')

        if ($runnerMode -eq 'ephemeral') {
            $lines.Add('      GH_APP_ID: "${GH_APP_ID:-}"')
            $lines.Add('      GH_APP_INSTALLATION_ID: "${GH_APP_INSTALLATION_ID:-}"')
            $lines.Add('      GH_APP_PRIVATE_KEY_PATH: "${GH_APP_PRIVATE_KEY_PATH:-}"')
            $lines.Add('      GITHUB_PAT: "${GITHUB_PAT:-}"')
        }

        if ($runnerMode -eq 'persistent' -or -not [string]::IsNullOrEmpty($appKeyHostPath)) {
            $lines.Add('    volumes:')
            $lines.Add('      - dind-certs:/certs:ro')
            $lines.Add('      - runner-toolcache:/opt/hostedtoolcache')
            $lines.Add('      - runner-mise:/opt/mise')
            $lines.Add('      - runner-pkgcache:/cache')
            $lines.Add('      - runner-work:/runner-work')
            if ($runnerMode -eq 'persistent') {
                $lines.Add("      - runner-config-${slug}:/opt/runner/config")
            }
            if (-not [string]::IsNullOrEmpty($appKeyHostPath) -and $runnerMode -eq 'ephemeral') {
                $lines.Add('      - ${GH_APP_PRIVATE_KEY_HOST_PATH}:${GH_APP_PRIVATE_KEY_PATH:-/run/secrets/github-app.pem}:ro')
            }
        }
    }

    if ($runnerMode -eq 'persistent') {
        $lines.Add('')
        $lines.Add('volumes:')
        foreach ($repo in $Repos) {
            $slug = ConvertTo-RepoSlug -Repo $repo
            $lines.Add("  runner-config-${slug}:")
        }
    }

    $tmpFile = "$ReposCompose.tmp.$PID"
    $content = ($lines -join "`n") + "`n"
    [System.IO.File]::WriteAllText($tmpFile, $content, [System.Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $tmpFile -Destination $ReposCompose -Force
    Write-Log "Generated $ReposCompose for $($Repos.Count) repository(ies) in $runnerMode mode."
}

function Assert-GhAuth {
    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
        Write-Err "GitHub CLI (gh) is required for this command."
        exit 1
    }
    $null = & gh auth status 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Err "GitHub CLI is not authenticated. Run 'gh auth login' first."
        exit 1
    }
}

function Invoke-Sync {
    param([string[]]$Repos)
    Write-ReposComposeFile -Repos $Repos
    if (Get-Command docker -ErrorAction SilentlyContinue) {
        Invoke-Compose -CommandArgs @('config', '-q')
        if ($LASTEXITCODE -ne 0) {
            Write-Err "docker compose config validation failed."
            exit $LASTEXITCODE
        }
        Write-Log "Validated Compose configuration."
    } else {
        Write-Log "docker CLI not found; skipped 'docker compose config' validation."
    }
}

function Invoke-Up {
    param([string[]]$Repos)
    Invoke-Sync -Repos $Repos
    $buildLocal = Get-EnvOrDefault -Name 'RUNNER_BUILD_LOCAL' -DefaultValue 'false'
    if ($buildLocal -eq 'true') {
        Invoke-Compose -CommandArgs @('up', '-d', '--build', '--remove-orphans')
    } else {
        Invoke-Compose -CommandArgs @('up', '-d', '--remove-orphans')
    }
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }
}

function Invoke-Down {
    Invoke-Compose -CommandArgs @('down', '--remove-orphans')
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }
}

function Get-RepoRunners {
    param([string]$Repo)
    $raw = (& gh api "repos/$Repo/actions/runners" 2>$null) -join "`n"
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($raw)) {
        return @()
    }
    try {
        $parsed = $raw | ConvertFrom-Json
        if ($null -ne $parsed -and $null -ne $parsed.runners) {
            return @($parsed.runners)
        }
    } catch {
        return @()
    }
    return @()
}

function Invoke-Register {
    param([string[]]$Repos)
    $runnerMode = Get-EnvOrDefault -Name 'RUNNER_MODE' -DefaultValue 'ephemeral'
    $runnerPrefix = Get-EnvOrDefault -Name 'RUNNER_NAME_PREFIX' -DefaultValue 'runner'

    if ($runnerMode -ne 'persistent') {
        Write-Err "'register' is intended for RUNNER_MODE=persistent (current: $runnerMode)."
        exit 1
    }

    Assert-GhAuth
    Invoke-Sync -Repos $Repos

    if ((Get-EnvOrDefault -Name 'RUNNER_BUILD_LOCAL' -DefaultValue 'false') -eq 'true') {
        Invoke-Compose -CommandArgs @('build')
        if ($LASTEXITCODE -ne 0) {
            exit $LASTEXITCODE
        }
    }

    Invoke-Compose -CommandArgs @('run', '--rm', '--no-deps', 'init-volumes')
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }

    foreach ($repo in $Repos) {
        $slug = ConvertTo-RepoSlug -Repo $repo
        $serviceName = "runner-$slug"
        $runnerName = "$runnerPrefix-$slug"

        $runners = @(Get-RepoRunners -Repo $repo)
        $matching = @($runners | Where-Object { $_.name -eq $runnerName })

        $baseArgs = @(Get-ComposeBaseArgs)
        $checkArgs = $baseArgs + @('run', '--rm', '--no-deps', '--entrypoint', 'sh', $serviceName, '-c', 'test -f /opt/runner/config/.runner && test -f /opt/runner/config/.credentials')
        $null = & docker @checkArgs 2>&1
        $hasLocal = ($LASTEXITCODE -eq 0)

        if ($matching.Count -gt 0 -and $hasLocal) {
            Write-Log "Skipping $repo ($runnerName already registered, id=$($matching[0].id))."
            continue
        }

        Write-Log "Registering persistent runner '$runnerName' for $repo..."
        $regTokenRaw = (& gh api -X POST "repos/$repo/actions/runners/registration-token" --jq '.token') -join ''
        if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($regTokenRaw)) {
            Write-Err "Failed to create registration token for $repo."
            exit 1
        }
        $regToken = $regTokenRaw.Trim()

        $regArgs = $baseArgs + @('run', '--rm', '--no-deps', '-e', 'DOCKER_HOST=', '-e', "REGISTRATION_TOKEN=$regToken", $serviceName, '--register-only')
        & docker @regArgs
        $regExit = $LASTEXITCODE
        $regToken = $null
        if ($regExit -ne 0) {
            exit $regExit
        }
    }
}

function Invoke-Deregister {
    param([string[]]$Repos)
    $runnerPrefix = Get-EnvOrDefault -Name 'RUNNER_NAME_PREFIX' -DefaultValue 'runner'
    $runnerMode = Get-EnvOrDefault -Name 'RUNNER_MODE' -DefaultValue 'ephemeral'

    Assert-GhAuth
    if (-not (Test-Path -LiteralPath $ReposCompose -PathType Leaf)) {
        Write-ReposComposeFile -Repos $Repos
    }

    $baseArgs = @(Get-ComposeBaseArgs)

    foreach ($repo in $Repos) {
        $slug = ConvertTo-RepoSlug -Repo $repo
        $serviceName = "runner-$slug"
        $runnerName = "$runnerPrefix-$slug"

        $stopArgs = $baseArgs + @('stop', $serviceName)
        $null = & docker @stopArgs 2>&1

        $runners = @(Get-RepoRunners -Repo $repo)
        $matching = @($runners | Where-Object { $_.name -eq $runnerName })
        if ($matching.Count -gt 0) {
            foreach ($r in $matching) {
                Write-Log "Deleting GitHub runner '$runnerName' (id=$($r.id)) from $repo..."
                $null = & gh api -X DELETE "repos/$repo/actions/runners/$($r.id)"
                if ($LASTEXITCODE -ne 0) {
                    Write-Err "Failed to delete runner id=$($r.id) from $repo."
                    exit $LASTEXITCODE
                }
            }
        } else {
            Write-Log "No GitHub runner named '$runnerName' found on $repo."
        }

        if ($runnerMode -eq 'persistent') {
            $cleanArgs = $baseArgs + @('run', '--rm', '--no-deps', '--entrypoint', 'sh', $serviceName, '-c', 'rm -f /opt/runner/config/.runner /opt/runner/config/.credentials /opt/runner/config/.credentials_rsaparams')
            $null = & docker @cleanArgs 2>&1
        }
    }
}

function Invoke-Status {
    param([string[]]$Repos)
    $runnerPrefix = Get-EnvOrDefault -Name 'RUNNER_NAME_PREFIX' -DefaultValue 'runner'

    if (Get-Command docker -ErrorAction SilentlyContinue) {
        Write-Log "Container status:"
        Invoke-Compose -CommandArgs @('ps')
    }

    $ghAvailable = $false
    if (Get-Command gh -ErrorAction SilentlyContinue) {
        $null = & gh auth status 2>&1
        if ($LASTEXITCODE -eq 0) {
            $ghAvailable = $true
        }
    }

    if ($ghAvailable) {
        Write-Output ''
        Write-Output ('{0,-35} {1,-30} {2,-10} {3,-8} {4}' -f 'REPOSITORY', 'RUNNER', 'STATUS', 'BUSY', 'LABELS')
        Write-Output ('{0,-35} {1,-30} {2,-10} {3,-8} {4}' -f '----------', '------', '------', '----', '------')
        foreach ($repo in $Repos) {
            $slug = ConvertTo-RepoSlug -Repo $repo
            $runnerName = "$runnerPrefix-$slug"
            $runners = @(Get-RepoRunners -Repo $repo)
            $match = $runners | Where-Object { $_.name -eq $runnerName } | Select-Object -First 1
            if ($null -ne $match) {
                $labelNames = @()
                if ($null -ne $match.labels) {
                    $labelNames = @($match.labels | ForEach-Object { $_.name })
                }
                $labels = $labelNames -join ','
                $busyStr = if ($match.busy) { 'true' } else { 'false' }
                Write-Output ('{0,-35} {1,-30} {2,-10} {3,-8} {4}' -f $repo, $runnerName, $match.status, $busyStr, $labels)
            } else {
                Write-Output ('{0,-35} {1,-30} {2,-10} {3,-8} {4}' -f $repo, $runnerName, 'unregistered', '-', '-')
            }
        }
    } else {
        Write-Log "gh CLI not authenticated; skipping GitHub API runner status."
    }
}

$cmd = ''
$i = 0
while ($i -lt $args.Count) {
    $arg = [string]$args[$i]
    switch -Exact ($arg) {
        '--env-file' {
            $i++
            if ($i -ge $args.Count -or [string]::IsNullOrWhiteSpace([string]$args[$i])) {
                Write-Err "--env-file requires a path argument."
                exit 1
            }
            $EnvFile = [string]$args[$i]
        }
        '-EnvFile' {
            $i++
            if ($i -ge $args.Count -or [string]::IsNullOrWhiteSpace([string]$args[$i])) {
                Write-Err "-EnvFile requires a path argument."
                exit 1
            }
            $EnvFile = [string]$args[$i]
        }
        '-h' {
            Show-Usage
            exit 0
        }
        '--help' {
            Show-Usage
            exit 0
        }
        '-Help' {
            Show-Usage
            exit 0
        }
        default {
            if ($arg -in @('sync', 'up', 'down', 'register', 'deregister', 'status')) {
                $cmd = $arg
            } else {
                Write-Err "Unknown argument: $arg"
                Show-Usage
                exit 1
            }
        }
    }
    $i++
}

if ([string]::IsNullOrEmpty($cmd)) {
    Show-Usage
    exit 1
}

Import-EnvFile -Path $EnvFile
$targetRepos = @(Get-TargetRepos)

switch -Exact ($cmd) {
    'sync'       { Invoke-Sync -Repos $targetRepos }
    'up'         { Invoke-Up -Repos $targetRepos }
    'down'       { Invoke-Down }
    'register'   { Invoke-Register -Repos $targetRepos }
    'deregister' { Invoke-Deregister -Repos $targetRepos }
    'status'     { Invoke-Status -Repos $targetRepos }
}
