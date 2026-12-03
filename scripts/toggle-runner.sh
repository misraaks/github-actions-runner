#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ENV_FILE="${ENV_FILE:-${REPO_ROOT}/.env}"
VAR_NAME="USE_SELF_HOSTED_RUNNER"

usage() {
    cat <<'EOF'
Usage: ./scripts/toggle-runner.sh [--env-file PATH] <on|off|status> [owner/repo ...]

Commands:
  on      Set USE_SELF_HOSTED_RUNNER=true on target repositories
  off     Set USE_SELF_HOSTED_RUNNER=false on target repositories
  status  Inspect USE_SELF_HOSTED_RUNNER and online runner counts across repositories

If no repositories are passed on the CLI, REPOS is read from .env.
EOF
}

err() {
    printf '[toggle-runner] ERROR: %s\n' "$*" >&2
}

load_repos_from_env() {
    local file="$1"
    local line val raw="" normalized item

    if [[ ! -f "${file}" ]]; then
        err "Environment file not found: ${file}"
        err "Pass repositories on the CLI or copy .env.example to .env."
        exit 1
    fi

    while IFS= read -r line || [[ -n "${line}" ]]; do
        line="${line%$'\r'}"
        [[ -z "${line}" || "${line}" =~ ^[[:space:]]*# ]] && continue
        if [[ "${line}" =~ ^[[:space:]]*(export[[:space:]]+)?REPOS=(.*)$ ]]; then
            val="${BASH_REMATCH[2]}"
            val="${val#"${val%%[![:space:]]*}"}"
            if [[ "${val}" =~ ^\"(.*)\"$ ]]; then
                val="${BASH_REMATCH[1]}"
            elif [[ "${val}" =~ ^\'(.*)\'$ ]]; then
                val="${BASH_REMATCH[1]}"
            fi
            raw="${val}"
        fi
    done < "${file}"

    normalized="${raw//,/ }"
    for item in ${normalized}; do
        item="${item#"${item%%[![:space:]]*}"}"
        item="${item%"${item##*[![:space:]]}"}"
        [[ -z "${item}" ]] && continue
        TARGET_REPOS+=("${item}")
    done
}

require_gh_auth() {
    if ! command -v gh >/dev/null 2>&1; then
        err "GitHub CLI (gh) is required."
        exit 1
    fi
    if ! gh auth status >/dev/null 2>&1; then
        err "GitHub CLI is not authenticated. Run 'gh auth login' first."
        exit 1
    fi
}

main() {
    local cmd=""
    local arg repo current_val runners_json total online

    TARGET_REPOS=()

    while [[ $# -gt 0 ]]; do
        arg="$1"
        case "${arg}" in
            --env-file)
                shift
                ENV_FILE="${1:-}"
                if [[ -z "${ENV_FILE}" ]]; then
                    err "--env-file requires a path argument."
                    exit 1
                fi
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            on|off|status)
                if [[ -n "${cmd}" ]]; then
                    err "Unexpected extra command: ${arg}"
                    exit 1
                fi
                cmd="${arg}"
                ;;
            *)
                if [[ "${arg}" =~ ^[^/[:space:]]+/[^/[:space:]]+$ ]]; then
                    TARGET_REPOS+=("${arg}")
                else
                    err "Invalid argument or repository format: ${arg}"
                    usage
                    exit 1
                fi
                ;;
        esac
        shift
    done

    if [[ -z "${cmd}" ]]; then
        usage
        exit 1
    fi

    if [[ "${#TARGET_REPOS[@]}" -eq 0 ]]; then
        if [[ -n "${REPOS:-}" ]]; then
            local normalized="${REPOS//,/ }" item
            for item in ${normalized}; do
                [[ -n "${item}" ]] && TARGET_REPOS+=("${item}")
            done
        else
            load_repos_from_env "${ENV_FILE}"
        fi
    fi

    if [[ "${#TARGET_REPOS[@]}" -eq 0 ]]; then
        err "No repositories specified."
        exit 1
    fi

    for repo in "${TARGET_REPOS[@]}"; do
        if [[ ! "${repo}" =~ ^[^/[:space:]]+/[^/[:space:]]+$ ]]; then
            err "Invalid repository format '${repo}'. Expected 'owner/repo'."
            exit 1
        fi
    done

    require_gh_auth

    case "${cmd}" in
        on)
            for repo in "${TARGET_REPOS[@]}"; do
                gh variable set "${VAR_NAME}" --body "true" --repo "${repo}"
                printf 'Set %s=true on %s\n' "${VAR_NAME}" "${repo}"
            done
            ;;
        off)
            for repo in "${TARGET_REPOS[@]}"; do
                gh variable set "${VAR_NAME}" --body "false" --repo "${repo}"
                printf 'Set %s=false on %s\n' "${VAR_NAME}" "${repo}"
            done
            ;;
        status)
            printf '%-35s %-25s %-14s\n' "REPOSITORY" "${VAR_NAME}" "ONLINE_RUNNERS"
            printf '%-35s %-25s %-14s\n' "----------" "------------------------" "--------------"
            for repo in "${TARGET_REPOS[@]}"; do
                current_val="$(gh variable get "${VAR_NAME}" --repo "${repo}" 2>/dev/null || echo "unset")"
                runners_json="$(gh api "repos/${repo}/actions/runners" 2>/dev/null || echo '{"total_count":0,"runners":[]}')"
                total="$(printf '%s' "${runners_json}" | jq -r '.total_count // (.runners | length)')"
                online="$(printf '%s' "${runners_json}" | jq -r '[.runners[] | select(.status == "online")] | length')"
                printf '%-35s %-25s %s/%s\n' "${repo}" "${current_val}" "${online}" "${total}"
            done
            ;;
    esac
}

main "$@"
