#!/usr/bin/env bash
set -euo pipefail

RUNNER_DIR="/opt/runner"
RUNNER_MODE="${RUNNER_MODE:-ephemeral}"
RUNNER_NAME="${RUNNER_NAME:-$(hostname)}"
RUNNER_GROUP="${RUNNER_GROUP:-}"
RUNNER_WORKDIR="${RUNNER_WORKDIR:-/runner-work}"
RUNNER_CONFIG_DIR="${RUNNER_CONFIG_DIR:-${RUNNER_DIR}/config}"
REGISTER_ONLY=false

for arg in "$@"; do
    case "${arg}" in
        --register-only)
            REGISTER_ONLY=true
            ;;
        *)
            echo "Unknown argument: ${arg}" >&2
            exit 1
            ;;
    esac
done

log() {
    printf '[entrypoint] %s\n' "$*"
}

err() {
    printf '[entrypoint] ERROR: %s\n' "$*" >&2
}

base64url_encode() {
    openssl base64 -e -A | tr '+/' '-_' | tr -d '='
}

mint_github_app_token() {
    local now iat exp header payload unsigned signature jwt resp token
    if [[ ! -r "${GH_APP_PRIVATE_KEY_PATH}" ]]; then
        err "GitHub App private key not readable at ${GH_APP_PRIVATE_KEY_PATH} (running as uid=$(id -u) gid=$(id -g))"
        return 1
    fi

    now="$(date +%s)"
    iat=$((now - 60))
    exp=$((now + 540))

    header="$(printf '{"alg":"RS256","typ":"JWT"}' | base64url_encode)"
    payload="$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' "${iat}" "${exp}" "${GH_APP_ID}" | base64url_encode)"
    unsigned="${header}.${payload}"
    signature="$(printf '%s' "${unsigned}" | openssl dgst -sha256 -sign "${GH_APP_PRIVATE_KEY_PATH}" | base64url_encode)"
    jwt="${unsigned}.${signature}"

    resp="$(curl -fsSL -X POST \
        -H "Accept: application/vnd.github+json" \
        -H "Authorization: Bearer ${jwt}" \
        -H "X-GitHub-Api-Version: 2026-03-10" \
        "https://api.github.com/app/installations/${GH_APP_INSTALLATION_ID}/access_tokens")"

    token="$(printf '%s' "${resp}" | jq -r '.token // empty')"
    if [[ -z "${token}" ]]; then
        err "Failed to obtain GitHub App installation access token."
        return 1
    fi
    printf '%s' "${token}"
}

resolve_api_auth_token() {
    if [[ -n "${GH_APP_ID:-}" && -n "${GH_APP_INSTALLATION_ID:-}" && -n "${GH_APP_PRIVATE_KEY_PATH:-}" ]]; then
        if [[ -n "${GITHUB_PAT:-}" ]]; then
            log "Both GitHub App credentials and GITHUB_PAT are set; preferring GitHub App authentication." >&2
        fi
        mint_github_app_token
        return $?
    fi
    if [[ -n "${GITHUB_PAT:-}" ]]; then
        printf '%s' "${GITHUB_PAT}"
        return 0
    fi
    return 1
}

fetch_runner_token() {
    local token_kind="$1" # registration-token | remove-token
    local api_path api_token resp runner_token

    if [[ "${token_kind}" == "registration-token" && -n "${REGISTRATION_TOKEN:-}" ]]; then
        printf '%s' "${REGISTRATION_TOKEN}"
        return 0
    fi

    if [[ -n "${GITHUB_REPO:-}" ]]; then
        api_path="repos/${GITHUB_REPO}/actions/runners/${token_kind}"
    elif [[ -n "${GITHUB_ORG:-}" ]]; then
        api_path="orgs/${GITHUB_ORG}/actions/runners/${token_kind}"
    else
        err "Either GITHUB_REPO or GITHUB_ORG must be set to fetch ${token_kind}."
        return 1
    fi

    api_token="$(resolve_api_auth_token)" || {
        err "No credentials configured (set REGISTRATION_TOKEN, GITHUB_PAT, or GH_APP_* variables)."
        return 1
    }

    resp="$(curl -fsSL -X POST \
        -H "Accept: application/vnd.github+json" \
        -H "Authorization: Bearer ${api_token}" \
        -H "X-GitHub-Api-Version: 2026-03-10" \
        "https://api.github.com/${api_path}")"

    runner_token="$(printf '%s' "${resp}" | jq -r '.token // empty')"
    if [[ -z "${runner_token}" ]]; then
        err "GitHub API did not return a ${token_kind}."
        return 1
    fi
    printf '%s' "${runner_token}"
}

resolve_target_url() {
    if [[ -n "${GITHUB_URL:-}" ]]; then
        printf '%s' "${GITHUB_URL}"
    elif [[ -n "${GITHUB_REPO:-}" ]]; then
        printf 'https://github.com/%s' "${GITHUB_REPO}"
    elif [[ -n "${GITHUB_ORG:-}" ]]; then
        printf 'https://github.com/%s' "${GITHUB_ORG}"
    else
        err "GITHUB_REPO, GITHUB_ORG, or GITHUB_URL must be set."
        return 1
    fi
}

wait_for_dind() {
    local attempts=60
    local i last_err=""
    if [[ -z "${DOCKER_HOST:-}" ]]; then
        return 0
    fi

    log "Waiting for Docker daemon at ${DOCKER_HOST}..."
    for ((i = 1; i <= attempts; i++)); do
        if [[ "${DOCKER_TLS_VERIFY:-0}" == "1" && -n "${DOCKER_CERT_PATH:-}" ]]; then
            if [[ -s "${DOCKER_CERT_PATH}/ca.pem" && -s "${DOCKER_CERT_PATH}/cert.pem" && -s "${DOCKER_CERT_PATH}/key.pem" ]]; then
                if last_err="$(docker info 2>&1 >/dev/null)"; then
                    log "Docker daemon is ready."
                    return 0
                fi
            fi
        elif last_err="$(docker info 2>&1 >/dev/null)"; then
            log "Docker daemon is ready."
            return 0
        fi
        sleep 2
    done

    err "Timed out waiting for Docker daemon at ${DOCKER_HOST}."
    if [[ -n "${last_err}" ]]; then
        err "Last Docker client error: ${last_err}"
    fi
    return 1
}

configure_runner() {
    local target_url="$1"
    local reg_token="$2"
    local mode_flag=()

    if [[ "${RUNNER_MODE}" == "ephemeral" ]]; then
        mode_flag+=(--ephemeral)
    fi

    local args=(
        --unattended
        --url "${target_url}"
        --token "${reg_token}"
        --name "${RUNNER_NAME}"
        --work "${RUNNER_WORKDIR}"
        --replace
        "${mode_flag[@]}"
    )

    if [[ -n "${RUNNER_GROUP}" ]]; then
        args+=(--runnergroup "${RUNNER_GROUP}")
    fi

    if [[ -n "${RUNNER_LABELS:-}" ]]; then
        args+=(--labels "${RUNNER_LABELS}")
    fi

    "${RUNNER_DIR}/config.sh" "${args[@]}"
}

link_persistent_config() {
    local f
    for f in .runner .credentials .credentials_rsaparams; do
        if [[ -e "${RUNNER_CONFIG_DIR}/${f}" ]]; then
            rm -f "${RUNNER_DIR}/${f}"
            ln -s "${RUNNER_CONFIG_DIR}/${f}" "${RUNNER_DIR}/${f}"
        fi
    done
}

persist_config_files() {
    local f
    mkdir -p "${RUNNER_CONFIG_DIR}"
    for f in .runner .credentials .credentials_rsaparams; do
        if [[ -f "${RUNNER_DIR}/${f}" && ! -L "${RUNNER_DIR}/${f}" ]]; then
            mv -f "${RUNNER_DIR}/${f}" "${RUNNER_CONFIG_DIR}/${f}"
            ln -s "${RUNNER_CONFIG_DIR}/${f}" "${RUNNER_DIR}/${f}"
        fi
    done
}

run_ephemeral() {
    local target_url="$1"
    local reg_token runner_pid=0

    cleanup_ephemeral() {
        local sig="$1"
        log "Received ${sig}; shutting down ephemeral runner..."
        if [[ "${runner_pid}" -gt 0 ]] && kill -0 "${runner_pid}" 2>/dev/null; then
            kill -s "${sig}" -- "-${runner_pid}" 2>/dev/null || kill -s "${sig}" "${runner_pid}" 2>/dev/null || true
            wait "${runner_pid}" 2>/dev/null || true
        fi
        if [[ -f "${RUNNER_DIR}/.runner" ]]; then
            local remove_token=""
            if remove_token="$(fetch_runner_token "remove-token")"; then
                log "Removing ephemeral runner registration..."
                if ! "${RUNNER_DIR}/config.sh" remove --token "${remove_token}"; then
                    err "Failed to remove ephemeral runner registration."
                fi
            else
                err "Failed to fetch remove-token during ephemeral shutdown."
            fi
        fi
        exit 0
    }

    trap 'cleanup_ephemeral TERM' TERM
    trap 'cleanup_ephemeral INT' INT

    rm -f "${RUNNER_DIR}/.runner" "${RUNNER_DIR}/.credentials" "${RUNNER_DIR}/.credentials_rsaparams"
    reg_token="$(fetch_runner_token "registration-token")"
    configure_runner "${target_url}" "${reg_token}"
    unset reg_token REGISTRATION_TOKEN

    log "Starting ephemeral runner '${RUNNER_NAME}' for ${target_url}..."
    set -m
    "${RUNNER_DIR}/run.sh" &
    runner_pid=$!
    set +m
    wait "${runner_pid}"
}

run_persistent() {
    local target_url="$1"
    local reg_token

    mkdir -p "${RUNNER_CONFIG_DIR}"

    if [[ -f "${RUNNER_CONFIG_DIR}/.runner" && -f "${RUNNER_CONFIG_DIR}/.credentials" ]]; then
        log "Reusing persisted runner registration from ${RUNNER_CONFIG_DIR}."
        rm -f "${RUNNER_DIR}/.path" "${RUNNER_DIR}/.env"
        link_persistent_config
    else
        log "Registering persistent runner '${RUNNER_NAME}' for ${target_url}..."
        rm -f "${RUNNER_DIR}/.runner" "${RUNNER_DIR}/.credentials" "${RUNNER_DIR}/.credentials_rsaparams"
        rm -f "${RUNNER_CONFIG_DIR}/.runner" "${RUNNER_CONFIG_DIR}/.credentials" "${RUNNER_CONFIG_DIR}/.credentials_rsaparams"
        reg_token="$(fetch_runner_token "registration-token")"
        configure_runner "${target_url}" "${reg_token}"
        unset reg_token REGISTRATION_TOKEN
        persist_config_files
    fi

    if [[ "${REGISTER_ONLY}" == "true" ]]; then
        log "Registration complete (--register-only)."
        return 0
    fi

    log "Starting persistent runner '${RUNNER_NAME}'..."
    exec "${RUNNER_DIR}/run.sh"
}

load_mise_env() {
    if [[ -r /opt/mise/env.sh ]]; then
        # shellcheck disable=SC1091
        source /opt/mise/env.sh
    fi
}

main() {
    local target_url
    mkdir -p "${RUNNER_WORKDIR}"
    load_mise_env
    cd "${RUNNER_DIR}"

    target_url="$(resolve_target_url)"
    wait_for_dind

    case "${RUNNER_MODE}" in
        ephemeral)
            if [[ "${REGISTER_ONLY}" == "true" ]]; then
                err "--register-only is only valid when RUNNER_MODE=persistent."
                exit 1
            fi
            run_ephemeral "${target_url}"
            ;;
        persistent)
            run_persistent "${target_url}"
            ;;
        *)
            err "Invalid RUNNER_MODE='${RUNNER_MODE}'. Expected 'ephemeral' or 'persistent'."
            exit 1
            ;;
    esac
}

main "$@"
