#!/usr/bin/env bash
set -euo pipefail

IMAGE="${TEST_IMAGE:-${1:-}}"
: "${IMAGE:?TEST_IMAGE must be set}"

docker run --rm --entrypoint bash "${IMAGE}" -c '
  set -euo pipefail
  test "$(id -u)" = "10001"
  test "$(id -g)" = "10001"
  test -x /opt/runner/entrypoint.sh
  test -x /opt/runner/hooks/job-started.sh
  test -x /opt/runner/hooks/job-completed.sh
  test "${AGENT_TOOLSDIRECTORY}" = "/opt/hostedtoolcache"
  test "${RUNNER_TOOL_CACHE}" = "/opt/hostedtoolcache"
  test "${VP_HOME}" = "/cache/vp"
  test "${UV_CACHE_DIR}" = "/runner-work/.uv-cache"
  test "${UV_PYTHON_INSTALL_DIR}" = "/cache/uv/python"
  test "${UV_TOOL_DIR}" = "/cache/uv/tools"
  test "${XDG_CACHE_HOME}" = "/cache/xdg"
  test "${PNPM_STORE_DIR}" = "/runner-work/.pnpm-store"
  test "${npm_config_store_dir}" = "/runner-work/.pnpm-store"
  test -w /opt/hostedtoolcache
  test -w /cache/vp
  test -w /cache/uv/python
  test -w /cache/uv/tools
  test -w /cache/xdg
  test -w /runner-work/.pnpm-store
  test -w /runner-work/.uv-cache
  git --version
  jq --version
  gh --version
  docker --version
  flock --version
  shellcheck --version
  /opt/runner/bin/Runner.Listener --version
'
