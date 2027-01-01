import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { test } from 'node:test'

const source = 'backend/api/lib/groupher_server_web/graphql/emotion_formatter.ex'
const fixture = 'backend/api/test/support/fixtures/shared_test.exs'
const archiveDir = 'backend/api/_build/test/lib/groupher_server/.mix'
const full = ['test', '--exclude', 'skip_ci', '--seed', '42', '--max-cases', '8']
const stale = [...full, '--stale']

function setup(t, { archive, change = 'edit', ci } = {}) {
  const root = mkdtempSync(path.join(tmpdir(), 'verify-affected-cli-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))
  const env = {
    ...(ci ? { CI: ci } : {}),
    PATH: path.join(root, 'bin') + path.delimiter + process.env.PATH,
    GIT_CONFIG_GLOBAL: '/dev/null',
    GIT_CONFIG_NOSYSTEM: '1',
    LOG: path.join(root, 'calls'),
  }
  const git = (...args) => execFileSync('git', args, { cwd: root, env })
  const write = (file, content) => {
    const target = path.join(root, file)
    mkdirSync(path.dirname(target), { recursive: true })
    writeFileSync(target, content)
  }
  const copy = (file) =>
    cpSync(new URL(file, import.meta.url), path.join(root, 'scripts', file), { recursive: true })
  mkdirSync(path.join(root, 'scripts'))
  copy('verify-affected.mjs')
  copy('testgraph/environment.mjs')
  copy('ci/frontend-vitest-report.mjs')

  mkdirSync(path.join(root, 'bin'))
  for (const runner of ['mix', 'vitest']) {
    writeFileSync(
      path.join(root, 'bin', runner),
      `#!/bin/sh
printf '%s\\n' "${runner} $*" >> "$LOG"
exit "$${runner.toUpperCase()}_STATUS"
`,
      { mode: 0o755 },
    )
  }
  // Vitest 经 process.execPath 启动，探针只在 CLI 子进程中替换它并记录档案读取。
  write(
    'probe.cjs',
    `
    const fs = require('node:fs')
    const { syncBuiltinESMExports } = require('node:module')
    const read = fs.readFileSync
    fs.readFileSync = (file, ...args) => {
      if (String(file).includes('/.mix/')) fs.appendFileSync(process.env.LOG, 'archive read\\n')
      return read(file, ...args)
    }
    syncBuiltinESMExports()
    process.execPath = require('node:path').resolve('bin/vitest')
  `,
  )
  write('.gitignore', '/bin/\n/calls\n/backend/api/_build/\n')
  const changedSource = change === 'counts' ? 'backend/api/lib/helper/emotion_counts.ex' : source
  write(changedSource, 'original\n')
  write(fixture, 'original\n')
  git('init', '-q')
  git('add', '.')
  const commit = () =>
    git('-c', 'user.name=Test', '-c', 'user.email=test@example.org', 'commit', '-qm', 'fixture')
  commit()
  if (archive) write(path.join(archiveDir, archive), '{}')
  if (change === 'test') write('backend/api/test/unit/example_test.exs', 'new test')
  else if (change === 'delete') git('rm', '-q', source)
  else if (change === 'rename') git('mv', source, source.replace('formatter', 'renamed'))
  else if (change === 'fixture') write(fixture, 'updated\n')
  else write(changedSource, 'updated\n')
  if (change === 'commit') {
    git('add', source)
    commit()
  }

  return (args, expected, { mix = 0, vitest = 0 } = {}) => {
    const result = spawnSync(
      process.execPath,
      ['--require', './probe.cjs', 'scripts/verify-affected.mjs', ...args],
      {
        cwd: root,
        env: { ...env, MIX_STATUS: String(mix), VITEST_STATUS: String(vitest) },
        encoding: 'utf8',
      },
    )
    const output = result.stdout + result.stderr
    assert.equal(result.status, vitest || mix, output)
    const calls = readFileSync(env.LOG, 'utf8').trim().split('\n')
    assert.ok(!calls.includes('archive read'), output)
    assert.deepEqual(
      calls.filter((call) => call !== 'archive read'),
      expected,
      output,
    )
  }
}

const mixCall = (args) => 'mix ' + args.join(' ')
const vitestCall =
  'vitest x --bun --no-install vitest --config frontend/core/vitest.config.mts run --maxWorkers 2'

for (const [label, options] of [
  ['missing archives', {}],
  ['local archive', { archive: 'affected-runtime.json' }],
  ['full index', { archive: 'runtime-index.json' }],
]) {
  test('default uses stale without reading archives with ' + label, (t) => {
    setup(t, options)([], [mixCall(stale)])
  })
}

for (const change of ['delete', 'rename', 'fixture', 'commit']) {
  test('full Mix for ' + change, (t) => {
    const args = change === 'commit' ? ['--base', 'HEAD~1'] : []
    setup(t, { change })(args, [mixCall(full)])
  })
}

test('Mix failure reaches the CLI caller', (t) => {
  setup(t)([], [mixCall(stale)], { mix: 7 })
})

test('Vitest failure survives a successful Mix run', (t) => {
  setup(t)(['--full'], [vitestCall, mixCall(full)], { vitest: 9 })
})

test('独立测试变更仍走原生 stale，不启动建档或重复执行', (t) => {
  setup(t, { change: 'test' })([], [mixCall(stale)])
})

test('连续模式拒绝空会话、隐式前端、孤立终态和 CI，不能退回其他执行路径', () => {
  for (const [args, ci, message] of [
    [['--continuous='], '', 'invalid-continuous-session'],
    [['--testgraph', '--continuous', 'sample'], '', 'requires local'],
    [['--finalize'], '', 'requires local'],
    [['--backend', '--testgraph', '--finalize', '--no-continuous'], '', 'conflicts'],
    [['--backend', '--testgraph', '--finalize'], 'true', 'requires local'],
    [['--backend', '--testgraph', '--continuous', 'sample'], 'true', 'requires local'],
  ]) {
    const result = spawnSync(process.execPath, ['scripts/verify-affected.mjs', ...args], {
      env: { ...process.env, CI: ci, GITHUB_ACTIONS: '' },
      encoding: 'utf8',
    })
    assert.equal(result.status, 1)
    assert.ok(result.stderr.includes(message), result.stderr)
    assert.equal(result.stdout, '')
  }
})

test('本地 CI=false 可用连续验证，CI=1 和 GitHub Actions 保留原生门禁', async (t) => {
  const { localVerification } = await import('./testgraph/environment.mjs')
  assert.equal(localVerification({ CI: 'false' }), true)
  assert.equal(localVerification({ CI: 'false', GITHUB_ACTIONS: 'true' }), false)
  setup(t, { ci: '1' })(['--backend', '--testgraph', '--full'], [mixCall(full)])
})
