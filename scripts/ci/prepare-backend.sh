#!/usr/bin/env bash
set -uo pipefail
backend_ci_root="${GITHUB_WORKSPACE:-$(cd ../.. && pwd)}"
phase() {
  node "$backend_ci_root/scripts/ci/backend-phase.mjs" "$@"
}

# 在分片、Seed 和 Workspace 注入各自数据库参数前统一编译环境。
prepare_application() {
  export MIX_ENV="${APP_ENV:?missing APP_ENV}"
  local cache=../../scripts/ci/elixir-app-cache.mjs
  phase application-cache-restore node "$cache" restore || return
  case "$MIX_ENV" in
    dev) phase application-compile mix compile --warnings-as-errors || return ;;
    test) phase application-compile mix compile || return ;;
    *) return 1 ;;
  esac
  if phase application-cache-record node "$cache" record; then
    echo "recorded=true" >> "$GITHUB_OUTPUT"
  else
    echo "::warning::Elixir application cache recording failed, continuing validation."
  fi
}

prepare_database() {
  cd ../.. || return
  phase postgres-image bash scripts/ci/postgres-image.sh groupher-postgres:15-roaringbitmap || return
  phase postgres-start docker run --detach --name groupher-postgres --publish 5432:5432 \
    --env POSTGRES_USER=postgres \
    --env POSTGRES_PASSWORD=postgres \
    --env POSTGRES_DB=groupher_server_test \
    groupher-postgres:15-roaringbitmap || return
  phase postgres-ready timeout 60 bash -c 'until docker exec groupher-postgres pg_isready -U postgres -d groupher_server_test; do sleep 1; done'
}

javascript_pid=''
if [ "${PREPARE_JS:-false}" = true ]; then
  (cd ../.. && phase javascript-install pnpm install --frozen-lockfile) &
  javascript_pid=$!
fi
prepare_database &
database_pid=$!
status=0
prepare_application || status=$?
wait "$database_pid" || status=$?
if [ -n "$javascript_pid" ]; then wait "$javascript_pid" || status=$?; fi
exit "$status"
