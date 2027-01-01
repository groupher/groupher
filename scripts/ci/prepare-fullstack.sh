#!/usr/bin/env bash
# 编译只读取配置；数据库创建、目标检查和迁移仍由后续隔离步骤负责。
set -uo pipefail
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

run_task() {
  local task="$1"
  shift
  local started=$SECONDS status=0
  "$@" || status=$?
  printf 'Full-stack preparation %s: %ss, exit=%s\n' "$task" "$((SECONDS - started))" "$status"
  return "$status"
}

prepare_frontend() {
  pnpm install --frozen-lockfile || return
  if [ "${LOAD_ONLY:-false}" != true ]; then
    bash "$script_dir/prepare-playwright.sh" || return
  fi
}

prepare_backend() {
  cd backend/api || return
  run_task backend-dependencies mix deps.get || return
  git diff --exit-code -- mix.lock || return
  (cd ../.. && node "$script_dir/elixir-app-cache.mjs" restore) || return
  run_task backend-compile mix compile || return
  (cd ../.. && node "$script_dir/elixir-app-cache.mjs" record) ||
    printf 'Elixir application cache: recording failed, continuing validation.\n' >&2
}

run_task postgres docker build -t groupher-e2e-db -f ops/postgres/Dockerfile ops/postgres &
image_pid=$!
run_task frontend prepare_frontend &
frontend_pid=$!
backend_pid=''
if [ "${LOAD_ONLY:-false}" != true ]; then
  run_task backend prepare_backend &
  backend_pid=$!
fi

# 任一路失败也必须等待其余任务，防止后台写入与后续步骤并发。
status=0
wait "$image_pid" || status=$?
wait "$frontend_pid" || status=$?
if [ -n "$backend_pid" ]; then wait "$backend_pid" || status=$?; fi
exit "$status"
