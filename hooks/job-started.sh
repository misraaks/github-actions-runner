#!/usr/bin/env bash
set -euo pipefail

# Ensure persistent shared cache subdirectories exist before each job runs.
mkdir -p \
    /cache/vp \
    /cache/uv/python \
    /cache/uv/tools \
    /cache/pip \
    /cache/go/mod \
    /cache/go/build \
    /cache/ansible/collections \
    /cache/xdg \
    /runner-work/.pnpm-store \
    /runner-work/.uv-cache
