#!/usr/bin/env bash
set -euo pipefail

# Clean job workspace contents after completion while preserving /cache, /opt/hostedtoolcache, /runner-work/.pnpm-store, and /runner-work/.uv-cache.
if [[ -n "${GITHUB_WORKSPACE:-}" ]] && [[ -d "${GITHUB_WORKSPACE}" ]]; then
    case "${GITHUB_WORKSPACE}" in
        /|/cache|/cache/*|/opt|/opt/*|/runner-work|/runner-work/.pnpm-store|/runner-work/.pnpm-store/*|/runner-work/.uv-cache|/runner-work/.uv-cache/*)
            echo "Refusing to clean unsafe GITHUB_WORKSPACE path: ${GITHUB_WORKSPACE}" >&2
            ;;
        *)
            find "${GITHUB_WORKSPACE}" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + 2>/dev/null || true
            ;;
    esac
fi

# Throttled (default: at most once per 24h) bounded DinD garbage collection.
# Preserves /cache/*, /runner-work/.pnpm-store, /runner-work/.uv-cache, and /opt/hostedtoolcache.
if command -v docker >/dev/null 2>&1; then
    GC_STATE_DIR="${DIND_GC_STATE_DIR:-/cache}"
    GC_STAMP="${GC_STATE_DIR}/.last-docker-gc"
    GC_LOCK="${GC_STATE_DIR}/.docker-gc.lock"
    GC_INTERVAL="${DIND_GC_INTERVAL_SECONDS:-86400}"
    [[ "${GC_INTERVAL}" =~ ^[0-9]+$ ]] || GC_INTERVAL=86400
    GC_CONTAINER_UNTIL="${DIND_GC_CONTAINER_UNTIL:-24h}"
    GC_IMAGE_UNTIL="${DIND_GC_IMAGE_UNTIL:-336h}"
    GC_BUILDER_KEEP_STORAGE="${DIND_GC_BUILDER_KEEP_STORAGE:-10GB}"

    is_gc_due() {
        local now_ts last_ts
        now_ts="$(date +%s)"
        last_ts=0
        if [[ -f "${GC_STAMP}" ]]; then
            last_ts="$(cat "${GC_STAMP}" 2>/dev/null || echo 0)"
            [[ "${last_ts}" =~ ^[0-9]+$ ]] || last_ts=0
        fi
        if (( now_ts - last_ts >= GC_INTERVAL )); then
            return 0
        fi
        return 1
    }

    run_dind_gc() {
        is_gc_due || return 0
        docker info >/dev/null 2>&1 || return 0

        date +%s > "${GC_STAMP}" 2>/dev/null || true
        # Order matters: reap exited containers first so orphaned anonymous volumes and unused images can be reclaimed.
        docker container prune -f --filter "until=${GC_CONTAINER_UNTIL}" >/dev/null 2>&1 || true
        # Prune anonymous volumes only (do NOT pass --all / -a so named volumes stay intact).
        docker volume prune -f >/dev/null 2>&1 || true
        docker image prune -af --filter "until=${GC_IMAGE_UNTIL}" >/dev/null 2>&1 || true
        docker builder prune -f --keep-storage="${GC_BUILDER_KEEP_STORAGE}" >/dev/null 2>&1 || true
    }

    if is_gc_due; then
        mkdir -p "${GC_STATE_DIR}" 2>/dev/null || true
        if command -v flock >/dev/null 2>&1; then
            (
                flock -n 9 || exit 0
                run_dind_gc
            ) 2>/dev/null 9>>"${GC_LOCK}" || true
        else
            run_dind_gc
        fi
    fi
fi
