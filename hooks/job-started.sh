#!/usr/bin/env bash
set -euo pipefail

# Ensure persistent shared cache subdirectories exist before each job runs.
mkdir -p \
    /cache/pnpm-store \
    /cache/uv \
    /cache/pip \
    /cache/go/mod \
    /cache/go/build \
    /cache/ansible/collections \
    /cache/xdg
