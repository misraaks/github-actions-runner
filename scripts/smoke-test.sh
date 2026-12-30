#!/usr/bin/env bash
set -euo pipefail

IMAGE="${TEST_IMAGE:-${1:-}}"
: "${IMAGE:?TEST_IMAGE must be set}"

docker run --rm --entrypoint bash "${IMAGE}" -c '
  set -euo pipefail
  test "$(id -u)" = "10001"
  test "$(id -g)" = "10001"
  test -x /opt/runner/entrypoint.sh
  test -x /opt/runner/init-tools.sh
  test -x /opt/runner/hooks/job-started.sh
  test -x /opt/runner/hooks/job-completed.sh
  test "${PNPM_STORE_DIR}" = "/runner-work/.pnpm-store"
  test "${npm_config_store_dir}" = "/runner-work/.pnpm-store"
  git --version
  jq --version
  gh --version
  mise --version
  docker --version
  flock --version
  /opt/runner/bin/Runner.Listener --version
  RUNNER_TOOLS="node@24" /opt/runner/init-tools.sh
  source /opt/mise/env.sh
  node --version | grep -Eq "^v24\."
'
