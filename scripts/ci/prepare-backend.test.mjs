import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import test from 'node:test'

const script = resolve('scripts/ci/prepare-backend.sh')

function prepare({ cache = 'validated', fail = '' } = {}) {
  const root = mkdtempSync(join(tmpdir(), 'backend-preparation-'))
  try {
    mkdirSync(join(root, 'backend/api'), { recursive: true })
    mkdirSync(join(root, 'scripts/ci'), { recursive: true })
    mkdirSync(join(root, 'bin'))
    const stub = `#!/usr/bin/env bash
name="$(basename "$0")"
echo "$name $*" >> "$MOCK_ROOT/events"
case "$name" in
  node)
    if [[ "$1" == */backend-phase.mjs ]]; then shift 2; exec "$@"; fi
    if [ "$2" = restore ]; then
      echo "cache $MOCK_CACHE" >> "$MOCK_ROOT/events"
      if [ "$MOCK_FAIL" = restore ]; then exit 31; fi
    fi ;;
  mix) if [ "$MOCK_FAIL" = compile ]; then exit 32; fi ;;
  pnpm) if [ "$MOCK_FAIL" = javascript ]; then exit 33; fi ;;
  docker) if [ "$MOCK_FAIL" = postgres ]; then exit 34; fi ;;
  timeout) if [ "$MOCK_FAIL" = ready ]; then exit 35; fi ;;
esac
`
    for (const name of ['node', 'mix', 'pnpm', 'docker', 'timeout'])
      writeFileSync(join(root, 'bin', name), stub, { mode: 0o755 })
    writeFileSync(join(root, 'scripts/ci/postgres-image.sh'), '#!/bin/bash\nexit 0\n')
    const result = spawnSync('bash', [script], {
      cwd: join(root, 'backend/api'),
      env: {
        ...process.env,
        PATH: join(root, 'bin') + ':' + process.env.PATH,
        APP_ENV: 'test',
        PREPARE_JS: 'true',
        GITHUB_OUTPUT: join(root, 'output'),
        MOCK_ROOT: root,
        MOCK_CACHE: cache,
        MOCK_FAIL: fail,
      },
      encoding: 'utf8',
    })
    return { ...result, events: readFileSync(join(root, 'events'), 'utf8') }
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
}

test('integration 热缓存与冷回退均执行原生 compile、独立 PG 和 JS 准备', () => {
  for (const cache of ['validated', 'cold compile']) {
    const result = prepare({ cache })
    assert.equal(result.status, 0, result.stderr)
    assert.match(result.events, new RegExp(`cache ${cache}`))
    assert.match(result.events, /node .*elixir-app-cache.mjs restore/)
    assert.match(result.events, /mix compile\n/)
    assert.match(result.events, /node .*elixir-app-cache.mjs record/)
    assert.match(result.events, /pnpm install --frozen-lockfile/)
    assert.match(result.events, /docker run .*POSTGRES_DB=groupher_server_test/)
    assert.match(result.events, /timeout 60 bash -c/)
  }
})

test('integration 独立准备的编译、缓存恢复、JS 和 PG 失败均阻止正式验证', () => {
  for (const [fail, status] of [
    ['restore', 31],
    ['compile', 32],
    ['javascript', 33],
    ['postgres', 34],
    ['ready', 35],
  ]) {
    const result = prepare({ fail })
    assert.equal(result.status, status, result.stderr)
    if (fail === 'restore' || fail === 'compile')
      assert.doesNotMatch(result.events, /elixir-app-cache.mjs record/)
  }
})
