Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot = Split-Path -Parent $ScriptDir
$EnvFile = if ($env:ENV_FILE) { $env:ENV_FILE } else { Join-Path $RepoRoot '.env' }
$VarName = 'USE_SELF_HOSTED_RUNNER'

function Show-Usage {
    @'
Usage: .\scripts\toggle-runner.ps1 [--env-file PATH] <on|off|status> [owner/repo ...]

Commands:
  on      Set USE_SELF_HOSTED_RUNNER=true on target repositories
  off     Set USE_SELF_HOSTED_RUNNER=false on target repositories
  status  Inspect USE_SELF_HOSTED_RUNNER and online runner counts across repositories

If no repositories are passed on the CLI, REPOS is read from .env.
'@
}

function Write-Err {
    param([string]$Message)
    [Console]::Error.WriteLine("[toggle-runner] ERROR: $Message")
}

function Get-ReposFromEnvFile {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Write-Err "Environment file not found: $Path"
        Write-Err "Pass repositories on the CLI or copy .env.example to .env."
        exit 1
    }

    $raw = ''
    $lines = [System.IO.File]::ReadAllLines($Path, [System.Text.UTF8Encoding]::new($false))
    foreach ($rawLine in $lines) {
        $line = $rawLine.TrimEnd("`r")
        if ([string]::IsNullOrWhiteSpace($line) -or $line -match '^\s*#') {
            continue
        }
        if ($line -match '^\s*(?:export\s+)?REPOS=(.*)$') {
            $val = $Matches[1].TrimStart()
            if ($val -match '^"(.*)"$') {
                $val = $Matches[1]
            } elseif ($val -match "^'(.*)'$") {
                $val = $Matches[1]
            }
            $raw = $val
        }
    }

    $list = New-Object System.Collections.Generic.List[string]
    $normalized = $raw -replace ',', ' '
    foreach ($token in ($normalized -split '\s+')) {
        $item = $token.Trim()
        if (-not [string]::IsNullOrEmpty($item)) {
            $list.Add($item)
        }
    }
    return $list.ToArray()
}

function Assert-GhAuth {
    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
        Write-Err "GitHub CLI (gh) is required."
        exit 1
    }
    $null = & gh auth status 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Err "GitHub CLI is not authenticated. Run 'gh auth login' first."
        exit 1
    }
}

$cmd = ''
$targetRepos = New-Object System.Collections.Generic.List[string]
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
            if ($arg -in @('on', 'off', 'status')) {
                if (-not [string]::IsNullOrEmpty($cmd)) {
                    Write-Err "Unexpected extra command: $arg"
                    exit 1
                }
                $cmd = $arg
            } elseif ($arg -match '^[^/\s]+/[^/\s]+$') {
                $targetRepos.Add($arg)
            } else {
                Write-Err "Invalid argument or repository format: $arg"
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

if ($targetRepos.Count -eq 0) {
    if (-not [string]::IsNullOrWhiteSpace($env:REPOS)) {
        $normalized = $env:REPOS -replace ',', ' '
        foreach ($token in ($normalized -split '\s+')) {
            $item = $token.Trim()
            if (-not [string]::IsNullOrEmpty($item)) {
                $targetRepos.Add($item)
            }
        }
    } else {
        foreach ($item in (Get-ReposFromEnvFile -Path $EnvFile)) {
            $targetRepos.Add($item)
        }
    }
}

if ($targetRepos.Count -eq 0) {
    Write-Err "No repositories specified."
    exit 1
}

foreach ($repo in $targetRepos) {
    if ($repo -notmatch '^[^/\s]+/[^/\s]+$') {
        Write-Err "Invalid repository format '$repo'. Expected 'owner/repo'."
        exit 1
    }
}

Assert-GhAuth

switch -Exact ($cmd) {
    'on' {
        foreach ($repo in $targetRepos) {
            & gh variable set $VarName --body 'true' --repo $repo
            if ($LASTEXITCODE -ne 0) {
                exit $LASTEXITCODE
            }
            Write-Output "Set $VarName=true on $repo"
        }
    }
    'off' {
        foreach ($repo in $targetRepos) {
            & gh variable set $VarName --body 'false' --repo $repo
            if ($LASTEXITCODE -ne 0) {
                exit $LASTEXITCODE
            }
            Write-Output "Set $VarName=false on $repo"
        }
    }
    'status' {
        Write-Output ('{0,-35} {1,-25} {2,-14}' -f 'REPOSITORY', $VarName, 'ONLINE_RUNNERS')
        Write-Output ('{0,-35} {1,-25} {2,-14}' -f '----------', '------------------------', '--------------')
        foreach ($repo in $targetRepos) {
            $varOutput = (& gh variable get $VarName --repo $repo 2>$null) -join ''
            if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($varOutput)) {
                $currentVal = 'unset'
            } else {
                $currentVal = $varOutput.Trim()
            }

            $total = 0
            $online = 0
            $raw = (& gh api "repos/$repo/actions/runners" 2>$null) -join "`n"
            if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($raw)) {
                try {
                    $parsed = $raw | ConvertFrom-Json
                    if ($null -ne $parsed) {
                        $runners = @()
                        if ($null -ne $parsed.runners) {
                            $runners = @($parsed.runners)
                        }
                        if ($null -ne $parsed.total_count) {
                            $total = [int]$parsed.total_count
                        } else {
                            $total = $runners.Count
                        }
                        $online = @($runners | Where-Object { $_.status -eq 'online' }).Count
                    }
                } catch {
                    $total = 0
                    $online = 0
                }
            }

            Write-Output ('{0,-35} {1,-25} {2}/{3}' -f $repo, $currentVal, $online, $total)
        }
    }
}
