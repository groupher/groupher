// 手动验收：隔离的真实 Mix 小项目，不读写业务数据库，也不代表业务套件的加速比。
import { localVerification } from './environment.mjs'
import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import {
  cpSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const cli = 'scripts/verify-affected.mjs'
const env = {
  ...process.env,
  NODE_PATH: join(process.cwd(), 'node_modules'),
  GIT_CONFIG_GLOBAL: '/dev/null',
  GIT_CONFIG_NOSYSTEM: '1',
}
const edits = [
  ['a', 1],
  ['b', 2],
  ['a', -1],
  ['b', 3],
  ['a', 4],
]

function scenario(warm, continuous) {
  const cwd = realpathSync(mkdtempSync(join(tmpdir(), 'testgraph-check-')))
  const api = join(cwd, 'backend/api')
  const git = (...args) => execFileSync('git', args, { cwd, env })
  const write = (name, value) => writeFileSync(join(api, name), value)
  const edit = (name, value) =>
    write(`lib/${name}.ex`, `defmodule ${name.toUpperCase()} do\n  def value, do: ${value}\nend\n`)
  const run = (...flags) => {
    const start = performance.now()
    const result = spawnSync(process.execPath, [cli, '--backend', '--testgraph', ...flags], {
      cwd,
      env,
      encoding: 'utf8',
      timeout: 60000,
    })
    if (result.error) throw result.error
    return {
      ms: Math.round(performance.now() - start),
      exit: result.status,
      log: result.stdout + result.stderr,
    }
  }
  try {
    for (const dir of ['lib', 'test', 'dev', 'config', 'priv', 'scripts'])
      mkdirSync(join(api, dir), { recursive: true })
    write(
      'mix.exs',
      `defmodule Sample.MixProject do
  use Mix.Project
  def project, do: [app: :groupher_server, version: "0.1.0"]
end
`,
    )
    write('mix.lock', '%{}\n')
    write('.tool-versions', '')
    write('test/test_helper.exs', 'ExUnit.start()\n')
    for (const name of ['a', 'b', 'c']) {
      edit(name, 0)
      const mod = name.toUpperCase()
      write(
        `test/${name}_test.exs`,
        `defmodule ${mod}Test do
  use ExUnit.Case
  test "nonnegative", do: assert(${mod}.value() >= 0)
end
`,
      )
    }
    writeFileSync(join(cwd, '.gitignore'), '.playwright/\nbackend/api/_build/\n')
    cpSync(new URL('../', import.meta.url), join(cwd, 'scripts'), { recursive: true })
    cpSync(new URL('../../scenarios', import.meta.url), join(cwd, 'scenarios'), { recursive: true })
    const dir = join(cwd, '.playwright/testgraph')
    mkdirSync(dir, { recursive: true })
    git('init', '-q')
    git('add', '.')
    git('-c', 'user.name=Test', '-c', 'user.email=test@example.org', 'commit', '-qm', 'sample')
    let setupMs = 0
    if (warm) {
      const setup = run('--full')
      setupMs = setup.ms
      assert.equal(setup.exit, 0, setup.log)
      readFileSync(join(cwd, '.playwright/testgraph/discovery.json'))
    }
    const steps = edits.map(([name, value], index) => {
      // Mix stale 清单使用秒级时间戳。模拟编辑间隔，不计入命令耗时。
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 1100)
      edit(name, value)
      const last = index === edits.length - 1
      const args = continuous ? [] : ['--no-continuous']
      if (last) args.push(continuous ? '--finalize' : '--full')
      const { ms, exit, log } = run(...args)
      const failed = index === 2 || (index === 3 && (continuous || exit !== 0))
      assert.equal(exit, failed ? 2 : 0, log)
      if (failed) assert.match(log, /nonnegative \(ATest\)/, log)
      if (continuous) {
        const state = JSON.parse(readFileSync(join(dir, 'continuous/default.json')))
        assert.equal(state.status, last ? 'complete' : 'pending', log)
        assert.equal(state.steps.length, index + 1)
        if (failed) assert.deepEqual(state.pendingFailures, ['test/a_test.exs'])
        if (index === 3) assert.equal(state.steps.at(-1).files[0], 'test/a_test.exs')
      }
      if (!last) return { ms, exit }
      const summary = JSON.parse(
        log
          .split('\n')
          .find((line) => line.startsWith('[TestGraph] {"id":'))
          .slice('[TestGraph] '.length),
      )
      assert.equal(summary.reconciled, 3, log)
      // lib 属于发现清单的共享输入，已有档案也必须重新发现。
      assert.equal(summary.cache.mode, warm ? 'rebuild' : 'cold', log)
      const { verificationId, attempt } = summary.bind
      const read = (...args) => JSON.parse(execFileSync(process.execPath, args, { cwd, env }))
      const detail = read('scripts/testgraph/read.mjs', verificationId, String(attempt), 'summary')
      assert.equal(detail.planDigest, summary.planDigest)
      assert.equal(detail.counts.completed, 3)
      if (continuous) assert.equal(read('scripts/testgraph/continuous.mjs').acceptedCurrent, true)
      return { ms, exit, cache: summary.cache.mode, discoveryMs: summary.times.discovery }
    })
    console.log(
      JSON.stringify({
        warm,
        continuous,
        setupMs,
        steps,
        totalMs: steps.reduce((sum, step) => sum + step.ms, 0),
      }),
    )
  } finally {
    rmSync(cwd, { recursive: true, force: true })
  }
}

if (!localVerification()) throw new Error('仅供本地对照')
for (const warm of [false, true]) {
  for (const continuous of [false, true]) scenario(warm, continuous)
}
