#!/usr/bin/env bash
set -uo pipefail

# 在分片、Seed 和 Workspace 注入各自数据库参数前统一编译环境。
export MIX_ENV="${APP_ENV:?missing APP_ENV}"
prepare_application() {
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
  docker build -t groupher-postgres:15-roaringbitmap -f ops/postgres/Dockerfile ops/postgres || return
  docker run --detach --name groupher-postgres --publish 5432:5432 \
    --env POSTGRES_USER=postgres \
    --env POSTGRES_PASSWORD=postgres \
    --env POSTGRES_DB=groupher_server_test \
    groupher-postgres:15-roaringbitmap || return
  timeout 60 bash -c 'until docker exec groupher-postgres pg_isready -U postgres -d groupher_server_test; do sleep 1; done'
}

prepare_database &
database_pid=$!
status=0
prepare_application || status=$?
wait "$database_pid" || status=$?
exit "$status"
