#!/usr/bin/env bash
# 两侧 checkout 独立编译。共享 pnpm、Hex 的安装串行，集群角色迁移及测量由 workflow 串行执行。
set -uo pipefail
export MIX_ENV=test
phase() {
  bun scripts/scenarios/sql-ci.mjs phase .playwright/scenarios/sql-ci/timings.ndjson "$@"
}
postgres() {
  phase postgres-image . bash scripts/ci/postgres-image.sh groupher-scenario-postgres || return
  phase postgres-start . docker run -d --name scenario-postgres -p 127.0.0.1:5432:5432 -e POSTGRES_PASSWORD=postgres groupher-scenario-postgres || return
  phase postgres-ready . timeout 60 bash -c 'until docker exec scenario-postgres pg_isready -h 127.0.0.1 -U postgres; do sleep 1; done'
}
install_deps() {
  local side=$1 root=$2
  if [ "$side" = baseline ]; then
    phase "$side-install" "$root" pnpm install --frozen-lockfile || return
  fi
  phase "$side-deps" "$root/backend/api" bash -e -o pipefail -c 'mix deps.get && git diff --exit-code -- mix.lock'
}
compile() {
  local side=$1 root=$2
  local cache="$PWD/scripts/ci/elixir-app-cache.mjs"
  export TEST_DB_NAME="groupher_scenario_sql_$side"
  if [ "$side" = baseline ] && [ "$BASELINE_CACHE" != true ]; then
    phase "$side-compile" "$root/backend/api" mix compile
    return
  fi
  (cd "$root" && node "$cache" restore) || return
  phase "$side-compile" "$root/backend/api" mix compile || return
  (cd "$root" && node "$cache" record) ||
    printf 'SQL %s application cache: recording failed, continuing validation.\n' "$side" >&2
}

postgres &
postgres_pid=$!
baseline_pid=''
baseline_status=skipped
if [ "$BASELINE_SUPPORTED" = true ]; then
  baseline_status=failure
  if install_deps baseline .scenario-baseline; then
    baseline_status=ready
  fi
fi
candidate_status=0
install_deps candidate . || candidate_status=$?
if [ "$baseline_status" = ready ]; then
  baseline_status=failure
  compile baseline .scenario-baseline &
  baseline_pid=$!
fi
if [ "$candidate_status" = 0 ]; then
  compile candidate . &
  candidate_pid=$!
  wait "$candidate_pid" || candidate_status=$?
fi
if [ -n "$baseline_pid" ] && wait "$baseline_pid"; then
  baseline_status=success
fi
wait "$postgres_pid" || candidate_status=$?
printf 'baseline=%s\n' "$baseline_status" >> "$GITHUB_OUTPUT" || exit 1
exit "$candidate_status"
