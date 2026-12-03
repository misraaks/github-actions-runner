#!/usr/bin/env bash
set -euo pipefail

# Clean job workspace contents after completion while preserving /cache, /opt/hostedtoolcache, /opt/mise, and /runner-work/.pnpm-store.
if [[ -z "${GITHUB_WORKSPACE:-}" ]] || [[ ! -d "${GITHUB_WORKSPACE}" ]]; then
    exit 0
fi

case "${GITHUB_WORKSPACE}" in
    /|/cache|/cache/*|/opt|/opt/*|/runner-work|/runner-work/.pnpm-store|/runner-work/.pnpm-store/*)
        echo "Refusing to clean unsafe GITHUB_WORKSPACE path: ${GITHUB_WORKSPACE}" >&2
        exit 0
        ;;
esac

find "${GITHUB_WORKSPACE}" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + 2>/dev/null || true
