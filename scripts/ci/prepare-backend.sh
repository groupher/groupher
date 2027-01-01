#!/usr/bin/env bash
set -uo pipefail

# 在分片、Seed 和 Workspace 注入各自数据库参数前统一编译环境。
prepare_application() {
  export MIX_ENV="${APP_ENV:?missing APP_ENV}"
  local cache=../../scripts/ci/elixir-app-cache.mjs
  node "$cache" restore || return
  case "$MIX_ENV" in
    dev) mix compile --warnings-as-errors || return ;;
    test) mix compile || return ;;
    *) return 1 ;;
  esac
  if node "$cache" record; then
    echo "recorded=true" >> "$GITHUB_OUTPUT"
  else
    echo "::warning::Elixir application cache recording failed, continuing validation."
  fi
}

prepare_database() {
  cd ../.. || return
  bash scripts/ci/postgres-image.sh groupher-postgres:15-roaringbitmap || return
  docker run --detach --name groupher-postgres --publish 5432:5432 \
    --env POSTGRES_USER=postgres \
    --env POSTGRES_PASSWORD=postgres \
    --env POSTGRES_DB=groupher_server_test \
    groupher-postgres:15-roaringbitmap || return
  timeout 60 bash -c 'until docker exec groupher-postgres pg_isready -U postgres -d groupher_server_test; do sleep 1; done'
}

prepare_javascript() {
  cd ../.. || return
  case "${PREPARE_JS_PROFILE:-full}" in
    full) pnpm install --frozen-lockfile ;;
    backend-partition)
      pnpm install --frozen-lockfile --filter @groupher/backend-auth... --filter @groupher/publisher... --filter @groupher/mcp-server... --filter @groupher/edge-router... ;;
    *) printf 'Unknown JavaScript preparation profile.\n' >&2; return 36 ;;
  esac
}

javascript_pid=''
if [ "${PREPARE_JS:-false}" = true ]; then
  prepare_javascript &
  javascript_pid=$!
fi
prepare_database &
database_pid=$!
status=0
prepare_application || status=$?
wait "$database_pid" || status=$?
if [ -n "$javascript_pid" ]; then wait "$javascript_pid" || status=$?; fi
exit "$status"
