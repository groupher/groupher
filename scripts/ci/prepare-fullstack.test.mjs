import assert from 'node:assert/strict'
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { spawnSync } from 'node:child_process'
import test from 'node:test'

const script = resolve('scripts/ci/prepare-fullstack.sh')
function prepare({ fail = '', loadOnly = false, database = false, early = false, badCache = false, contracts = false, marker = 'groupher-scenarios:groupher_e2e_123' } = {}) {
  const root = mkdtempSync(join(tmpdir(), 'fullstack-preparation-'))
  try {
    mkdirSync(join(root, 'backend/api'), { recursive: true })
    mkdirSync(join(root, 'bin'))
    const stub = `#!/usr/bin/env bash
name="$(basename "$0")"
if [ "$name" = setsid ]; then exec "$@"; fi
if [ "$name" = timeout ]; then
  if [ "$1" = -k ]; then shift 2; fi
  shift
  exec "$@"
fi
if [ "$name" = python3 ]; then
  if [[ "$1" = */postgres-cache.py ]]; then
    test -z "\${GITHUB_OUTPUT:-}" && test "$PG_CACHE_WRITE" = false || exit 18
    test "$PG_CACHE_RESTORE_ONLY" = true || exit 18
    touch "$MOCK_ROOT/docker.started"
    set -- "image restore"
  else
    test -z "\${PG_CACHE_KEY:-}\${PG_CACHE_HIT:-}\${PG_CACHE_WRITE:-}\${CONTRACT_NODE:-}\${EARLY_POSTGRES:-}\${PREPARE_E2E_DATABASE:-}\${PLAYWRIGHT_APT_CACHE:-}\${GITHUB_OUTPUT:-}" || exit 18
    set -- "contract cache"
  fi
fi
if [ "$name" = contract-node ]; then
  test -z "\${PG_CACHE_KEY:-}\${PG_CACHE_HIT:-}\${PG_CACHE_WRITE:-}\${CONTRACT_NODE:-}\${EARLY_POSTGRES:-}\${PREPARE_E2E_DATABASE:-}\${PLAYWRIGHT_APT_CACHE:-}\${GITHUB_OUTPUT:-}" || exit 18
  test "$1" = --test || exit 18
  set -- contracts
fi
if [ "$name" = node ]; then set -- "scripts/ci/$(basename "$1")" "$2"; fi
command="$name $*"
case "$command" in
  'mix run --no-start'*) command='mix run --no-start' ;;
  'docker run '*) command='docker run' ;;
  'docker exec -i scenarios-db psql'*) command='mark database' ;;
  'docker exec scenarios-db psql'*) command='read marker' ;;
  'git diff --exit-code -- mix.lock')
    if grep -qx 'done read marker' "$MOCK_ROOT/events"; then command='verify migration lock'; fi
    ;;
esac
printf 'start %s\\n' "$command" >> "$MOCK_ROOT/events"
case "$name $*" in
  'docker exec scenarios-db psql'*)
    printf '%s\\n' "$MOCK_MARKER"
    ;;
  'pnpm exec playwright install'*)
    if [ "$PREPARE_E2E_DATABASE" = true ] && [ -z "$MOCK_FAIL" ] && [ "$MOCK_MARKER" = "groupher-scenarios:groupher_e2e_123" ]; then
      until grep -qx 'done mix ecto.migrate' "$MOCK_ROOT/events"; do sleep 0.01; done
    fi
    ;;
  'docker build'*|'pnpm install'*|'mix deps.get')
    touch "$MOCK_ROOT/$name.started"
    if [ "$LOAD_ONLY" != true ]; then
      for task in docker pnpm mix; do
        until [ -f "$MOCK_ROOT/$task.started" ]; do sleep 0.01; done
      done
    fi
    ;;
esac
# 完成标记用于核对任一路失败后其余后台任务仍已被收取。
sleep 0.02
printf 'done %s\\n' "$command" >> "$MOCK_ROOT/events"
if [ "$command" = "python3 image restore" ] && [ "$MOCK_BAD_CACHE" = true ]; then exit 75; fi
if [ "$command" = "$MOCK_FAIL" ]; then exit 17; fi
`
    for (const command of ['docker', 'pnpm', 'mix', 'git', 'node', 'timeout', 'setsid', 'python3', 'contract-node']) {
      writeFileSync(join(root, 'bin', command), stub, { mode: 0o755 })
    }
    const run = (...args) => spawnSync('bash', [script, ...args], {
      cwd: root,
      timeout: 5000,
      encoding: 'utf8',
      env: { ...process.env, PATH: `${join(root, 'bin')}:${process.env.PATH}`, MOCK_ROOT: root, MOCK_FAIL: fail, MOCK_BAD_CACHE: String(badCache), LOAD_ONLY: String(loadOnly), PREPARE_E2E_DATABASE: String(database), MOCK_MARKER: marker,
        GITHUB_ACTIONS: 'true', GITHUB_JOB: 'scenarios', GITHUB_RUN_ID: '123', RUNNER_ENVIRONMENT: 'github-hosted',
        DB_HOST: '127.0.0.1', DB_NAME: 'groupher_e2e_123', MIX_ENV: 'dev',
        RUNNER_TEMP: root, GITHUB_OUTPUT: join(root, 'output'), PG_CACHE_KEY: early ? 'test' : '',
        PG_CACHE_HIT: String(early), PG_CACHE_WRITE: 'true', EARLY_POSTGRES: String(early),
        CONTRACT_NODE: contracts ? join(root, 'bin', 'contract-node') : '',
        PLAYWRIGHT_APT_CACHE: '' },
    })
    if (early) assert.equal(run('start').status, 0)
    const result = run()
    if (early) assert.equal(run('cleanup').status, 0)
    assert.equal(result.error, undefined)
    const events = readFileSync(join(root, 'events'), 'utf8').trim().split('\n')
    const trace = (phase) => events.filter((event) => event.startsWith(phase)).join('\n')
    return { status: result.status, events, calls: trace('start '), done: trace('done '), output: result.stdout }
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
}

function assertOrder(events, ...steps) {
  let previous = -1
  for (const step of steps) {
    const at = events.indexOf(step)
    assert.notEqual(at, -1, `缺少事件 ${step}`)
    assert.equal(events.lastIndexOf(step), at, `重复事件 ${step}`)
    assert.ok(at > previous, `事件顺序错误 ${step}`)
    previous = at
  }
}

test('三路准备同时开始，deps 和锁文件核对成功后才编译，不启动数据库或应用', () => {
  const result = prepare()
  assert.equal(result.status, 0)
  assert.match(result.done, /mix compile/)
  assert.match(result.done, /pnpm exec playwright install --with-deps chromium/)
  assertOrder(result.events, 'done mix deps.get', 'start git diff --exit-code -- mix.lock', 'done git diff --exit-code -- mix.lock', 'start mix compile')
  assert.doesNotMatch(result.calls, /docker run|ecto|mix run|phx.server/)
  for (const task of ['postgres', 'frontend', 'backend']) assert.match(result.output, new RegExp(`${task}: .*exit=0`))
})
for (const fail of ['docker build -t groupher-e2e-db -f ops/postgres/Dockerfile ops/postgres', 'pnpm install --frozen-lockfile', 'pnpm exec playwright install --with-deps chromium', 'node scripts/ci/elixir-app-cache.mjs restore', 'mix deps.get', 'git diff --exit-code -- mix.lock', 'mix compile']) {
  test(`${fail} 失败传播并等待其他准备结束`, () => {
    const result = prepare({ fail })
    assert.equal(result.status, 17)
    assert.match(result.done, /docker build/)
    assert.match(result.done, /pnpm install/)
    assert.match(result.done, /mix deps.get/)
    if (fail === 'mix deps.get') assert.doesNotMatch(result.calls, /git diff/)
    if (fail === 'mix deps.get' || fail.startsWith('git diff') || fail.endsWith('restore'))
      assert.doesNotMatch(result.calls, /mix compile/)
    else assert.match(result.done, /mix compile/)
  })
}
test('缓存记录失败仍继续验证', () => {
  const result = prepare({ fail: 'node scripts/ci/elixir-app-cache.mjs record' })
  assert.equal(result.status, 0)
  assert.match(result.done, /elixir-app-cache.mjs record/)
})
test('load-only 保留原准备范围', () => {
  const result = prepare({ loadOnly: true })
  assert.equal(result.status, 0)
  assert.match(result.done, /docker build/)
  assert.match(result.done, /pnpm install/)
  assert.doesNotMatch(result.calls, /mix |git |playwright/)
})

test('隔离库只在镜像与编译完成后迁移，与前端准备重叠', () => {
  const result = prepare({ database: true })
  assert.equal(result.status, 0)
  assertOrder(result.events, 'start docker build -t groupher-e2e-db -f ops/postgres/Dockerfile ops/postgres', 'done docker build -t groupher-e2e-db -f ops/postgres/Dockerfile ops/postgres', 'start docker run')
  assertOrder(result.events, 'start mix compile', 'done mix compile', 'start docker run', 'done docker run',
    'start docker exec scenarios-db pg_isready -h 127.0.0.1 -U postgres -d groupher_e2e_123',
    'done docker exec scenarios-db pg_isready -h 127.0.0.1 -U postgres -d groupher_e2e_123',
    'start mark database', 'done mark database', 'start read marker', 'done read marker',
    'start verify migration lock', 'done verify migration lock', 'start mix run --no-start', 'done mix run --no-start',
    'start node scripts/ci/backend-db-template.mjs restore-empty', 'done node scripts/ci/backend-db-template.mjs restore-empty',
    'start mix ecto.migrate', 'done mix ecto.migrate')
  assertOrder(result.events, 'start pnpm exec playwright install --with-deps chromium',
    'start mix ecto.migrate', 'done mix ecto.migrate', 'done pnpm exec playwright install --with-deps chromium')
  assert.match(result.output, /database-migrate: .*exit=0/)
})

test('标记异常或编译失败阻止迁移，仍等待前端收尾', () => {
  for (const options of [{ marker: 'wrong' }, { fail: 'mix compile' }]) {
    const result = prepare({ database: true, ...options })
    assert.notEqual(result.status, 0)
    assert.doesNotMatch(result.calls, /mix ecto.migrate/)
    assert.match(result.done, /pnpm exec playwright install/)
  }
})

test('隔离库准备失败原样传播，阻断后续步骤并等待前端收尾', () => {
  for (const fail of ['docker run', 'mark database', 'read marker', 'verify migration lock', 'mix run --no-start', 'mix ecto.migrate']) {
    const result = prepare({ database: true, fail })
    assert.equal(result.status, 17, fail)
    assertOrder(result.events, 'start ' + fail, 'done ' + fail)
    assertOrder(result.events, 'start pnpm exec playwright install --with-deps chromium',
      'done pnpm exec playwright install --with-deps chromium')
    if (fail !== 'mix ecto.migrate') assert.doesNotMatch(result.calls, /mix ecto.migrate/)
  }
})

test('热镜像提前启动，合约检查使用独立 Node 与环境，编译后才迁移', () => {
  const result = prepare({ early: true, database: true, contracts: true })
  assert.equal(result.status, 0)
  assertOrder(result.events, 'start python3 image restore', 'done python3 image restore',
    'start docker run', 'done read marker', 'start mix run --no-start', 'start mix ecto.migrate')
  assertOrder(result.events, 'done mix compile', 'start mix run --no-start')
  assertOrder(result.events, 'start contract-node contracts', 'done contract-node contracts', 'start python3 contract cache')
  assert.doesNotMatch(result.calls, /docker build/)
})

test('坏归档只尝试一次恢复，常规构建成功后再启动并迁移，构建失败仍阻断', () => {
  const build = 'docker build -t groupher-e2e-db -f ops/postgres/Dockerfile ops/postgres'
  for (const fail of ['', build]) {
    const result = prepare({ early: true, database: true, badCache: true, fail })
    assert.equal(result.status, fail ? 17 : 0)
    assertOrder(result.events, 'start python3 image restore', 'done python3 image restore',
      'start ' + build, 'done ' + build)
    if (fail) assert.doesNotMatch(result.calls, /docker run|mix ecto.migrate/)
    else assertOrder(result.events, 'done ' + build, 'start docker run', 'done read marker',
      'start mix ecto.migrate', 'done mix ecto.migrate')
  }
})

test('提前启动失败保留错误码，禁止迁移并等待其他准备结束', () => {
  for (const fail of ['python3 image restore', 'docker run', 'mark database']) {
    const result = prepare({ early: true, database: true, fail })
    assert.equal(result.status, 17, fail)
    assert.doesNotMatch(result.calls, /mix ecto.migrate/)
    assert.match(result.done, /pnpm exec playwright install/)
  }
})

test('空库模板恢复失败阻断迁移和浏览器准备', () => {
  const result = prepare({ database: true, fail: 'node scripts/ci/backend-db-template.mjs restore-empty' })
  assert.equal(result.status, 17)
  assert.doesNotMatch(result.calls, /mix ecto.migrate/)
  assert.match(result.done, /pnpm exec playwright install/)
})
