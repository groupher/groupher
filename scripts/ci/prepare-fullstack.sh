#!/usr/bin/env bash
# 编译只读取配置；镜像和后端完成后，隔离库迁移与前端准备重叠。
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

prepare_database() {
  set -euo pipefail
  test "$GITHUB_ACTIONS" = true
  test "$GITHUB_JOB" = scenarios
  test "$RUNNER_ENVIRONMENT" = github-hosted
  [[ "$GITHUB_RUN_ID" =~ ^[0-9]+$ ]]
  test "$DB_NAME" = "groupher_e2e_$GITHUB_RUN_ID"
  test "$DB_HOST" = 127.0.0.1
  test "$MIX_ENV" = dev
  local started=$SECONDS
  docker run -d --name scenarios-db --network host -e POSTGRES_PASSWORD=postgres -e POSTGRES_DB="$DB_NAME" groupher-e2e-db -c listen_addresses=127.0.0.1
  if ! timeout 60 bash -c 'until docker exec scenarios-db pg_isready -h 127.0.0.1 -U postgres -d "$DB_NAME"; do sleep 1; done'; then
    docker logs scenarios-db
    return 1
  fi
  docker exec -i scenarios-db psql -X -v ON_ERROR_STOP=1 -U postgres -d "$DB_NAME" <<'SQL'
SELECT format('COMMENT ON DATABASE %I IS %L', current_database(), 'groupher-scenarios:' || current_database()) \gexec
SQL
  local marker
  marker=$(docker exec scenarios-db psql -X -At -v ON_ERROR_STOP=1 -U postgres -d "$DB_NAME" -c "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname = current_database()")
  test "$marker" = "groupher-scenarios:groupher_e2e_$GITHUB_RUN_ID"
  printf 'Full-stack preparation database-start: %ss\n' "$((SECONDS - started))"
  cd backend/api
  git diff --exit-code -- mix.lock
  mix run --no-start -e '
    config = GroupherServer.Repo.config()
    true = Mix.env() == :dev
    true = config[:database] == "groupher_e2e_" <> System.fetch_env!("GITHUB_RUN_ID")
    true = config[:hostname] == "127.0.0.1"
  '
  run_task database-migrate mix ecto.migrate
}

run_task postgres bash "$script_dir/postgres-image.sh" groupher-e2e-db &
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
if [ -n "$backend_pid" ]; then wait "$backend_pid" || status=$?; fi
if [ "$status" = 0 ] && [ -n "$backend_pid" ] && [ "${PREPARE_E2E_DATABASE:-false}" = true ]; then
  prepare_database &
  database_pid=$!
  wait "$database_pid" || status=$?
fi
wait "$frontend_pid" || status=$?
exit "$status"
