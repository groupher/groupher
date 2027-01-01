import assert from 'node:assert/strict'
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { spawnSync } from 'node:child_process'
import test from 'node:test'

const script = resolve('scripts/ci/prepare-fullstack.sh')
function prepare({ fail = '', loadOnly = false, database = false, marker = 'groupher-scenarios:groupher_e2e_123' } = {}) {
  const root = mkdtempSync(join(tmpdir(), 'fullstack-preparation-'))
  try {
    mkdirSync(join(root, 'backend/api'), { recursive: true })
    mkdirSync(join(root, 'bin'))
    const stub = `#!/usr/bin/env bash
name="$(basename "$0")"
if [ "$name" = timeout ]; then shift; exec "$@"; fi
if [ "$name" = node ]; then set -- "scripts/ci/$(basename "$1")" "$2"; fi
printf '%s %s\\n' "$name" "$*" >> "$MOCK_ROOT/calls"
case "$name $*" in
  'docker exec scenarios-db psql'*)
    printf '%s\n' "$MOCK_MARKER"
    ;;
  'pnpm exec playwright install'*)
    if [ "$PREPARE_E2E_DATABASE" = true ] && [ -z "$MOCK_FAIL" ] && [ "$MOCK_MARKER" = "groupher-scenarios:groupher_e2e_123" ]; then
      until grep -q 'mix ecto.migrate' "$MOCK_ROOT/done"; do sleep 0.01; done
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
printf '%s %s\\n' "$name" "$*" >> "$MOCK_ROOT/done"
if [ "$name $*" = "$MOCK_FAIL" ]; then exit 17; fi
`
    for (const command of ['docker', 'pnpm', 'mix', 'git', 'node', 'timeout']) {
      writeFileSync(join(root, 'bin', command), stub, { mode: 0o755 })
    }
    const result = spawnSync('bash', [script], {
      cwd: root,
      timeout: 5000,
      encoding: 'utf8',
      env: { ...process.env, PATH: `${join(root, 'bin')}:${process.env.PATH}`, MOCK_ROOT: root, MOCK_FAIL: fail, LOAD_ONLY: String(loadOnly), PREPARE_E2E_DATABASE: String(database), MOCK_MARKER: marker,
        GITHUB_ACTIONS: 'true', GITHUB_JOB: 'scenarios', GITHUB_RUN_ID: '123', RUNNER_ENVIRONMENT: 'github-hosted',
        DB_HOST: '127.0.0.1', DB_NAME: 'groupher_e2e_123', MIX_ENV: 'dev' },
    })
    assert.equal(result.error, undefined)
    return { status: result.status, calls: readFileSync(join(root, 'calls'), 'utf8'), done: readFileSync(join(root, 'done'), 'utf8'), output: result.stdout }
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
}

test('三路准备同时开始，deps 和锁文件核对成功后才编译，不启动数据库或应用', () => {
  const result = prepare()
  assert.equal(result.status, 0)
  assert.match(result.done, /mix compile/)
  assert.match(result.done, /pnpm exec playwright install --with-deps chromium/)
  assert.ok(result.calls.indexOf('mix deps.get') < result.calls.indexOf('git diff --exit-code -- mix.lock'))
  assert.ok(result.calls.indexOf('git diff --exit-code -- mix.lock') < result.calls.indexOf('mix compile'))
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
  for (const command of ['docker build', 'mix compile']) {
    assert.ok(result.done.indexOf(command) < result.done.indexOf('docker run'))
  }
  assert.ok(result.done.indexOf('mix run --no-start') < result.done.indexOf('mix ecto.migrate'))
  assert.ok(result.done.indexOf('mix ecto.migrate') < result.done.indexOf('pnpm exec playwright install'))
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
