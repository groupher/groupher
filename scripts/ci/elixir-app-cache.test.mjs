import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import {
  mkdtempSync,
  mkdirSync,
  readFileSync,
  readdirSync,
  rmSync,
  symlinkSync,
  utimesSync,
  writeFileSync,
} from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import test from 'node:test'
import { inputs, record, restore, cachePaths } from './elixir-app-cache.mjs'

// 无数据库、依赖或监听器的真实 Mix 编译，核对清单行为及运行时配置。
test('真实 Mix：冷/热缓存、动态数据库、源码、配置和工具链失效', () => {
  const root = mkdtempSync(path.join(os.tmpdir(), 'groupher-elixir-cache-'))
  const api = path.join(root, 'backend/api')
  const env = { ...process.env, MIX_ENV: 'dev', DB_NAME: 'isolated_first', ERL_FLAGS: '+S 2:2' }
  const timings = []
  const run = (...args) => {
    const started = performance.now()
    const result = execFileSync('mix', args, { cwd: api, env, encoding: 'utf8' })
    timings.push({
      command: args.join(' '),
      ms: Math.round(performance.now() - started),
      compiled: /Compiling/.test(result),
    })
    return result
  }
  try {
    mkdirSync(path.join(api, 'config'), { recursive: true })
    mkdirSync(path.join(api, 'lib'))
    writeFileSync(
      path.join(api, 'mix.exs'),
      `defmodule CacheProbe.MixProject do
  use Mix.Project
  def project, do: [app: :groupher_server, version: "0.1.0", elixir: ">= 1.14.0"]
  def application, do: []
end
`,
    )
    writeFileSync(
      path.join(api, 'config/config.exs'),
      'import Config\nconfig :groupher_server, database: System.get_env("DB_NAME"), mode: :first\n',
    )
    writeFileSync(
      path.join(api, 'lib/probe.ex'),
      'defmodule CacheProbe do\n  @mode Application.compile_env(:groupher_server, :mode)\n  def value, do: {@mode, 1}\nend\n',
    )
    writeFileSync(path.join(root, '.gitignore'), '_build/\n')
    execFileSync('git', ['init', '-q', root])
    const key = () => inputs(root, env)
    assert.equal(restore(root, key()), false)
    assert.match(run('compile'), /Compiling 1 file/)
    record(root, key())
    const original = key()
    const future = new Date(Date.now() + 5000)
    for (const { file } of original.entries) utimesSync(path.join(root, file), future, future)
    assert.equal(restore(root, key()), true)
    assert.doesNotMatch(run('compile'), /Compiling/)
    env.DB_NAME = 'isolated_second'
    assert.equal(key().key, original.key)
    assert.equal(restore(root, key()), true)
    assert.doesNotMatch(run('compile'), /Compiling/)
    assert.match(
      run(
        'run',
        '--no-start',
        '-e',
        'IO.inspect(Application.fetch_env!(:groupher_server, :database))',
      ),
      /isolated_second/,
    )
    writeFileSync(
      path.join(api, 'lib/probe.ex'),
      readFileSync(path.join(api, 'lib/probe.ex'), 'utf8').replace(', 1}', ', 2}'),
    )
    assert.notEqual(key().key, original.key)
    assert.equal(restore(root, key()), false)
    assert.match(run('compile'), /Compiling 1 file/)
    assert.match(run('run', '--no-start', '-e', 'IO.inspect(CacheProbe.value())'), /first, 2/)
    record(root, key())
    writeFileSync(
      path.join(api, 'config/config.exs'),
      readFileSync(path.join(api, 'config/config.exs'), 'utf8').replace(':first', ':second'),
    )
    assert.equal(restore(root, key()), false)
    assert.match(run('compile'), /Compiling 1 file/)
    assert.match(run('run', '--no-start', '-e', 'IO.inspect(CacheProbe.value())'), /second, 2/)
    record(root, key())
    assert.notEqual(inputs(root, env, 'different toolchain').key, key().key)
    assert.equal(restore(root, inputs(root, env, 'different toolchain')), false)
    assert.match(run('compile'), /Compiling 1 file/)
    record(root, key())
    assert.notEqual(inputs(root, { ...env, MIX_TARGET: 'other' }).key, key().key)
    for (const variable of ['MIX_BUILD_PATH', 'MIX_DEPS_PATH']) {
      assert.throws(() => inputs(root, { ...env, [variable]: 'custom' }), new RegExp(variable))
    }
    const testInputs = inputs(root, { ...env, MIX_ENV: 'test' })
    assert.notEqual(testInputs.key, key().key)
    assert.equal(restore(root, testInputs), false)
    assert.ok(readdirSync(cachePaths(root).app).includes('ebin'))
    writeFileSync(
      cachePaths(root).manifest,
      JSON.stringify({ key: key().key, entries: [null], beams: [] }),
    )
    assert.equal(restore(root, key()), false)
    assert.match(run('compile'), /Compiling 1 file/)
    record(root, key())
    writeFileSync(cachePaths(root).manifest, '{invalid')
    assert.equal(restore(root, key()), false)
    assert.match(run('compile'), /Compiling 1 file/)
    record(root, key())
    const beam = readdirSync(path.join(cachePaths(root).app, 'ebin')).find((file) =>
      file.endsWith('.beam'),
    )
    writeFileSync(path.join(cachePaths(root).app, 'ebin', beam), 'corrupt')
    assert.equal(restore(root, key()), false)
    assert.match(run('compile'), /Compiling 1 file/)
    record(root, key())
    rmSync(path.join(cachePaths(root).app, 'ebin', beam))
    assert.equal(restore(root, key()), false)
    symlinkSync(path.join(api, 'mix.exs'), path.join(api, 'linked.exs'))
    assert.throws(key, /普通文件/)
    console.log(JSON.stringify({ mixCacheProbe: timings }))
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})
