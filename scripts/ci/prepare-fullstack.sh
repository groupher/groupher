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

validate_target() {
  set -euo pipefail
  test "$GITHUB_ACTIONS" = true
  test "$GITHUB_JOB" = scenarios
  test "$RUNNER_ENVIRONMENT" = github-hosted
  [[ "$GITHUB_RUN_ID" =~ ^[0-9]+$ ]]
  test "$DB_NAME" = "groupher_e2e_$GITHUB_RUN_ID"
  test "$DB_HOST" = 127.0.0.1
  test "$MIX_ENV" = dev
}

start_database() {
  set -euo pipefail
  validate_target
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
}

migrate_database() {
  set -euo pipefail
  validate_target
  cd backend/api
  git diff --exit-code -- mix.lock
  mix run --no-start -e '
    config = GroupherServer.Repo.config()
    true = Mix.env() == :dev
    true = config[:database] == "groupher_e2e_" <> System.fetch_env!("GITHUB_RUN_ID")
    true = config[:hostname] == "127.0.0.1"
  '
  (cd ../.. && node scripts/ci/backend-db-template.mjs restore-empty dev scenarios-db "$DB_NAME" browser) || return
  run_task database-migrate mix ecto.migrate
}

prepare_contracts() {
  local node_path=$CONTRACT_NODE
  unset CONTRACT_NODE EARLY_POSTGRES PREPARE_E2E_DATABASE PG_CACHE_KEY PG_CACHE_HIT PG_CACHE_WRITE PLAYWRIGHT_APT_CACHE GITHUB_OUTPUT
  export PATH="$(dirname "$node_path"):$PATH"
  "$node_path" --test scripts/ci/fullstack-workers.test.mjs scripts/ci/prepare-fullstack.test.mjs scripts/ci/prepare-playwright.test.mjs || return
  python3 scripts/ci/postgres-cache.test.py
}

# 只在 PR 热命中时提前启动，跨步骤只读本次 Runner 临时目录中的状态。
state="${RUNNER_TEMP:-}/groupher-early-postgres"
case "${1:-}" in
  start)
    set -e
    validate_target
    test "${PG_CACHE_HIT:-}" = true
    test -n "$RUNNER_TEMP"
    mkdir -m 700 "$state"
    env -u GITHUB_OUTPUT -u GITHUB_ENV -u GITHUB_PATH PG_CACHE_WRITE=false PG_CACHE_RESTORE_ONLY=true \
      setsid timeout -k 5 120 bash "$0" image-start </dev/null >"$state/log" 2>&1 &
    echo "$!" > "$state/pid"
    exit 0 ;;
  image-start)
    trap 'echo "$?" > "$state/result"' EXIT
    run_task postgres bash "$script_dir/postgres-image.sh" groupher-e2e-db || {
      status=$?
      if [ "$status" != 75 ]; then exit "$status"; fi
      touch "$state/cold" || exit 1
      exit 0
    }
    start_database
    exit 0 ;;
  cleanup)
    test -n "$RUNNER_TEMP" || exit 1
    validate_target
    if [[ -f "$state/pid" && ! -s "$state/result" ]]; then
      pid=$(cat "$state/pid")
      if [[ "$pid" =~ ^[0-9]+$ ]] && grep -aq 'prepare-fullstack.sh' "/proc/$pid/cmdline"; then
        kill -TERM -- "-$pid" || true
      fi
    fi
    rm -f "$state/pid" "$state/log" "$state/result" "$state/cold"
    rmdir "$state" 2>/dev/null || true
    exit 0 ;;
esac

wait_for_image() {
  local started=$SECONDS result
  while [ ! -s "$state/result" ]; do
    if (( SECONDS - started >= 120 )); then return 124; fi
    if [ ! -f "$state/pid" ] || ! kill -0 "$(cat "$state/pid")" 2>/dev/null; then
      [ -s "$state/result" ] && break
      cat "$state/log" >&2
      return 1
    fi
    sleep 0.2
  done
  cat "$state/log" || return
  read -r result < "$state/result" || return
  if [ "$result" != 0 ]; then return "$result"; fi
  if [ -f "$state/cold" ]; then
    # 同一不可变缓存键不能覆盖，直接走 Dockerfile，避免再次恢复坏归档。
    PG_CACHE_KEY='' run_task postgres bash "$script_dir/postgres-image.sh" groupher-e2e-db
  fi
}

contracts_pid=''
if [ -n "${CONTRACT_NODE:-}" ]; then
  run_task contracts prepare_contracts &
  contracts_pid=$!
fi
if [ "${EARLY_POSTGRES:-false}" = true ]; then
  wait_for_image &
else
  run_task postgres bash "$script_dir/postgres-image.sh" groupher-e2e-db &
fi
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
  if [ "${EARLY_POSTGRES:-false}" != true ] || [ -f "$state/cold" ]; then
    start_database &
    database_pid=$!
    wait "$database_pid" || status=$?
  fi
  if [ "$status" = 0 ]; then
    migrate_database &
    database_pid=$!
    wait "$database_pid" || status=$?
  fi
fi
wait "$frontend_pid" || status=$?
if [ -n "$contracts_pid" ]; then wait "$contracts_pid" || status=$?; fi
exit "$status"
