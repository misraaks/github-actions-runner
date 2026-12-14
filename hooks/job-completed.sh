#!/usr/bin/env bash
set -euo pipefail

# Clean job workspace contents after completion while preserving /cache, /opt/hostedtoolcache, /opt/mise, and /runner-work/.pnpm-store.
if [[ -n "${GITHUB_WORKSPACE:-}" ]] && [[ -d "${GITHUB_WORKSPACE}" ]]; then
    case "${GITHUB_WORKSPACE}" in
        /|/cache|/cache/*|/opt|/opt/*|/runner-work|/runner-work/.pnpm-store|/runner-work/.pnpm-store/*)
            echo "Refusing to clean unsafe GITHUB_WORKSPACE path: ${GITHUB_WORKSPACE}" >&2
            ;;
        *)
            find "${GITHUB_WORKSPACE}" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + 2>/dev/null || true
            ;;
    esac
fi

# Throttled (at most once per 24h) bounded DinD image & BuildKit cache garbage collection.
if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    GC_STAMP="/cache/.last-docker-gc"
    NOW_TS="$(date +%s)"
    LAST_TS=0
    if [[ -f "${GC_STAMP}" ]]; then
        LAST_TS="$(cat "${GC_STAMP}" 2>/dev/null || echo 0)"
        [[ "${LAST_TS}" =~ ^[0-9]+$ ]] || LAST_TS=0
    fi
    if (( NOW_TS - LAST_TS >= 86400 )); then
        mkdir -p /cache
        date +%s > "${GC_STAMP}" 2>/dev/null || true
        docker image prune -f --filter "until=168h" >/dev/null 2>&1 || true
        docker builder prune -f --keep-storage=10GB >/dev/null 2>&1 || true
    fi
fi
