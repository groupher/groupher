import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  cpSync,
  mkdtempSync,
  mkdirSync,
  readFileSync,
  readdirSync,
  rmSync,
  statSync,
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
    mkdirSync(path.join(api, 'test'))
    writeFileSync(path.join(api, 'test/topic_test.exs'), '# 普通运行时断言\n')
    writeFileSync(path.join(root, '.gitignore'), '_build/\n')
    execFileSync('git', ['init', '-q', root])
    const key = () => inputs(root, env)
    assert.equal(restore(root, key()), false)
    assert.match(run('compile'), /Compiling 1 file/)
    record(root, key())
    const original = key()
    writeFileSync(path.join(api, 'test/topic_test.exs'), '# 更改断言，不进入 dev 编译\n')
    assert.equal(key().key, original.key)
    assert.equal(restore(root, key()), true)
    assert.doesNotMatch(run('compile'), /Compiling/)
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

for (const mixEnv of ['test', 'dev']) {
  test(`${mixEnv} v2 只复用普通 ExUnit 脚本变更，已编译模块与环境仍严格失效`, (t) => {
    const root = mkdtempSync(path.join(os.tmpdir(), 'groupher-test-cache-'))
    t.after(() => rmSync(root, { recursive: true, force: true }))
    const api = path.join(root, 'backend/api')
    const env = { MIX_ENV: mixEnv, TEST_SAMPLE: 'one' }
    const key = () => inputs(root, env, 'fixture-toolchain')
    const write = (file, value) => {
      const target = path.join(api, file)
      mkdirSync(path.dirname(target), { recursive: true })
      writeFileSync(target, value)
    }
    execFileSync('git', ['init', '-q', root])
    write('.gitignore', '_build/\n')
    write('mix.exs', 'String.ends_with?(file, "_test.exs")')
    write('lib/app.ex', 'defmodule App do\nend')
    write('test/topic_test.exs', 'System.get_env("TEST_SAMPLE")')
    write('test/support/support_test.exs', 'support')
    write('test/fixtures/data_test.exs', 'fixtures')
    write('test/helper/fixture_test.exs', 'helper')
    write('test/helpers/fixture_test.exs', 'helpers')
    write('test/test_helper.exs', 'helper')
    write('test/other.ex', 'compiled')
    const original = key()
    assert.equal(original.version, 2)
    assert.ok(!original.entries.some(({ file }) => file.endsWith('/topic_test.exs')))
    const { app, manifest } = cachePaths(root, mixEnv)
    mkdirSync(path.join(app, 'ebin'), { recursive: true })
    mkdirSync(path.join(app, '.mix'), { recursive: true })
    writeFileSync(path.join(app, '.mix/compile.elixir'), 'compiled')
    writeFileSync(path.join(app, 'ebin/app.beam'), 'beam')
    record(root, original)
    write('test/topic_test.exs', 'System.get_env("TEST_SAMPLE")\n# changed assertion')
    assert.equal(key().key, original.key)
    const mtime = new Date(Date.now() + 5000)
    const testFile = path.join(api, 'test/topic_test.exs')
    utimesSync(testFile, mtime, mtime)
    assert.equal(restore(root, key()), true)
    assert.equal(readFileSync(testFile, 'utf8').includes('changed assertion'), true)
    assert.equal(Math.round(statSync(testFile).mtimeMs), mtime.getTime())
    env.TEST_SAMPLE = 'two'
    assert.equal(key().key, original.key, 'ordinary test runtime environment does not invalidate compilation')
    env.TEST_SAMPLE = 'one'
    assert.notEqual(
      inputs(root, { ...env, MIX_ENV: mixEnv === 'dev' ? 'test' : 'dev' }, 'fixture-toolchain').key,
      original.key,
    )
    for (const file of [
      'test/support/support_test.exs',
      'test/fixtures/data_test.exs',
      'test/helper/fixture_test.exs',
      'test/helpers/fixture_test.exs',
      'mix.exs',
      'test/test_helper.exs',
      'test/other.ex',
      'lib/app.ex',
    ]) {
      const previous = readFileSync(path.join(api, file), 'utf8')
      write(file, previous + '\n# edit')
      assert.notEqual(key().key, original.key)
      write(file, previous)
    }
    write('lib/app.ex', '@external_resource "test/topic_test.exs"')
    const linked = key()
    write('test/topic_test.exs', 'new external data')
    assert.notEqual(key().key, linked.key)
    write('lib/app.ex', 'defmodule App do\nend')
    write('mix.exs', 'Code.require_file("test/topic_test.exs")')
    const script = key()
    write('test/topic_test.exs', 'changed script')
    assert.notEqual(key().key, script.key)
    const saved = JSON.parse(readFileSync(manifest, 'utf8'))
    writeFileSync(manifest, JSON.stringify({ ...saved, version: 1 }))
    assert.equal(restore(root, original), false)
  })
}

test('dev AST guard 对无法确认的脚本依赖保守保留，UTF-8 大输入不截断', (t) => {
  const root = mkdtempSync(path.join(os.tmpdir(), 'groupher-script-guard-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))
  const script = (file, content) => {
    mkdirSync(path.dirname(path.join(root, file)), { recursive: true })
    writeFileSync(path.join(root, file), content)
    return { file, hash: createHash('sha256').update(content).digest('hex') }
  }
  const scripts = [
    script('backend/api/config/linked_checkout_guard.exs', '# 已保留配置脚本'),
    script(
      'backend/api/test/support/linked.exs',
      'Code.require_file(System.get_env("UNKNOWN_SCRIPT"))',
    ),
    script('backend/api/test/support/simple.exs', '# 已知的支持资源'),
    script('backend/api/test/support/nested.exs', 'Code.require_file("simple.exs", __DIR__)'),
    script(
      'backend/api/dev/seed/probe.exs',
      'Code.require_file("../../test/support/nested.exs", __DIR__)',
    ),
  ]
  const bad = [
    ['glob', 'defmodule Probe do; @files Path.wildcard("test/**/*"); end'],
    ['bracket', 'defmodule Probe do; @files Path.wildcard("test/[ab]"); end'],
    ['directory', 'defmodule Probe do; @files File.ls!("test"); end'],
    ['chain', 'Code.require_file("test/support/linked.exs")'],
    ['alias', 'defmodule Probe do; alias File, as: F; @data F.read!(path); end'],
    ['import', 'defmodule Probe do; import File; @data read!(path); end'],
    ['erlang', 'defmodule Probe do; @data :file.read_file(path); end'],
    [
      'macro',
      'defmodule Probe do; defmacro load(path), do: quote(do: Code.require_file(unquote(path))); end',
    ],
    ['resource', 'defmodule Probe do; @external_resource System.get_env("RESOURCE"); end'],
    ['support', 'defmodule Probe do; @external_resource "test/helpers/shared_test.exs"; end'],
    ['read', 'defmodule Probe do; @data File.read!(Path.join(["test", name])); end'],
    ['compiler', 'defmodule Probe do; def run(_), do: File.read!(path); end'],
    ['broken', 'defmodule Probe do; @data File.read!('],
  ].map(([name, content]) => ({
    file:
      name === 'compiler'
        ? 'backend/api/lib/mix/tasks/compile/custom.ex'
        : `backend/api/lib/${name}.ex`,
    content,
  }))
  const good = [
    {
      file: 'backend/api/lib/runtime.ex',
      content: 'defmodule Probe do; def read(path), do: File.read!(path); end',
    },
    {
      file: 'backend/api/config/dev.exs',
      content: 'Code.require_file("linked_checkout_guard.exs", __DIR__)',
    },
    {
      file: 'backend/api/lib/unicode.ex',
      content:
        'defmodule Probe do\n@external_resource Path.expand("../priv/data.json", __DIR__)\n@data File.read!(@external_resource)\n# ' +
        '中文'.repeat(250_000) +
        '\nend',
    },
  ]
  good.push({ file: 'backend/api/lib/seed.ex', content: 'Code.require_file("dev/seed/probe.exs")' })
  const check = (sources) =>
    JSON.parse(
      execFileSync('elixir', [path.join(import.meta.dirname, 'elixir-script-inputs.exs')], {
        input: Buffer.from(JSON.stringify({ root, sources, scripts }), 'utf8'),
        encoding: 'utf8',
        maxBuffer: 1024 * 1024,
      }),
    )
  const result = check([...bad, ...good])
  assert.equal(result.safe, false)
  assert.deepEqual(result.unsafeFiles.sort(), bad.map(({ file }) => file).sort())
  assert.equal(check(good).safe, true)
  writeFileSync(path.join(root, 'backend/api/test/support/simple.exs'), '# 编译判定后资源漂移')
  assert.equal(check([good.at(-1)]).safe, false)
})

test('真实 Mix 保留兼容历史，业务单文件只重编依赖闭包并删除已移除模块', () => {
  const root = mkdtempSync(path.join(os.tmpdir(), 'groupher-incremental-cache-'))
  const api = path.join(root, 'backend/api')
  const env = {...process.env, MIX_ENV: 'test', ERL_FLAGS: '+S 2:2'}
  const write = (file, value) => writeFileSync(path.join(api,file),value)
  const compile = () => execFileSync('mix',['compile'],{cwd:api,env,encoding:'utf8'})
  const current = () => inputs(root,env)
  try {
    mkdirSync(path.join(api,'lib'),{recursive:true})
    execFileSync('git',['init','-q',root])
    writeFileSync(path.join(root,'.gitignore'),'_build/\n')
    write('mix.exs','defmodule Incremental.MixProject do\nuse Mix.Project\ndef project, do: [app: :groupher_server, version: "0.1.0"]\nend\n')
    write('lib/leaf.ex','defmodule Incremental.Leaf do\ndef value, do: 1\nend\n')
    write('lib/consumer.ex','defmodule Incremental.Consumer do\n@value Incremental.Leaf.value()\ndef value, do: @value\nend\n')
    write('lib/independent.ex','defmodule Incremental.Independent do\ndef value, do: :stable\nend\n')
    assert.match(compile(), /Compiling 3 files/)
    record(root,current())
    const original = current()
    const beam = path.join(cachePaths(root,'test').app,'ebin/Elixir.Incremental.Independent.beam')
    const mtime = statSync(beam).mtimeMs
    write('lib/leaf.ex','defmodule Incremental.Leaf do\ndef value, do: 2\nend\n')
    assert.equal(current().incrementalKey,original.incrementalKey)
    assert.notEqual(current().key,original.key)
    assert.equal(restore(root,current()),false)
    assert.match(compile(),/Compiling 2 files/)
    assert.equal(statSync(beam).mtimeMs,mtime)
    record(root,current())
    rmSync(path.join(api,'lib/independent.ex'))
    assert.equal(restore(root,current()),false)
    compile()
    assert.ok(!readdirSync(path.dirname(beam)).includes(path.basename(beam)))
    console.log(JSON.stringify({incrementalProbe:{cold:3,sourceChange:2,independentBeamPreserved:true,deletedModuleRemoved:true}}))
  } finally {rmSync(root,{recursive:true,force:true})}
})

test('同轮共享编译拒绝错run/SHA、未来attempt、缺失身份与损坏清单，允许失败任务重跑消费旧成功产物', () => {
  const root = mkdtempSync(path.join(os.tmpdir(), 'groupher-shared-cache-'))
  const previous = Object.fromEntries(['CI_SHARED_COMPILED','GITHUB_RUN_ID','GITHUB_RUN_ATTEMPT'].map((key) => [key,process.env[key]]))
  try {
    const api = path.join(root,'backend/api')
    mkdirSync(api,{recursive:true})
    execFileSync('git',['init','-q',root])
    writeFileSync(path.join(api,'mix.exs'),'fixture')
    execFileSync('git',['add','.'],{cwd:root})
    execFileSync('git',['-c','user.name=Fixture','-c','user.email=fixture@example.invalid','commit','-qm','fixture'],{cwd:root})
    const current = inputs(root,{MIX_ENV:'test'},'fixture-toolchain')
    const {app,manifest} = cachePaths(root,'test')
    mkdirSync(path.join(app,'ebin'),{recursive:true})
    mkdirSync(path.join(app,'.mix'))
    writeFileSync(path.join(app,'ebin/fixture.beam'),'beam')
    writeFileSync(path.join(app,'.mix/compile.elixir'),'manifest')
    record(root,current)
    const saved=JSON.parse(readFileSync(manifest,'utf8'))
    const execution=execFileSync('git',['rev-parse','HEAD'],{cwd:root,encoding:'utf8'}).trim()
    const save=(provenance) => writeFileSync(manifest,JSON.stringify({...saved,provenance}))
    process.env.CI_SHARED_COMPILED='true'; process.env.GITHUB_RUN_ID='123';process.env.GITHUB_RUN_ATTEMPT='2'
    const identity={execution,run:'123',attempt:1}
    save(identity)
    assert.equal(restore(root,current),true)
    for (const bad of [null,{...identity,execution:'0'.repeat(40)},{...identity,run:'456'},{...identity,attempt:3}]) {
      save(bad);assert.throws(()=>restore(root,current),/shared compilation/)
    }
    save(identity)
    writeFileSync(path.join(app,'.mix/compile.elixir'),'corrupt')
    assert.throws(()=>restore(root,current),/integrity/)
  } finally {
    for (const [key,value] of Object.entries(previous)) {if(value===undefined)delete process.env[key];else process.env[key]=value}
    rmSync(root,{recursive:true,force:true})
  }
})


test('Home观察运行时变量不改变编译身份，实际源码与其他环境仍参与核验', (t) => {
  const root = mkdtempSync(path.join(os.tmpdir(), 'groupher-home-runtime-cache-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))
  const source = 'backend/api/lib/groupher_server/cms/seeds/home_observation.ex'
  const actual = readFileSync(source, 'utf8')
  const target = path.join(root, source)
  mkdirSync(path.dirname(target), { recursive: true })
  writeFileSync(target, actual)
  writeFileSync(path.join(root, 'backend/api/lib/probe.ex'), 'System.get_env("COMPILE_PROBE")')
  execFileSync('git', ['init', '-q', root])
  for (const MIX_ENV of ['dev', 'test']) {
    const environment = { MIX_ENV, COMPILE_PROBE: 'one' }
    const original = inputs(root, environment, 'fixture-toolchain')
    for (const name of ['GROUPHER_HOME_OBSERVATION', 'GROUPHER_HOME_OBSERVATION_REQUIRED']) {
      assert.ok(actual.includes(`System.get_env("${name}")`), '夹具必须保留实际运行时读取')
      assert.equal(inputs(root, { ...environment, [name]: 'consumer-runtime-value' }, 'fixture-toolchain').key, original.key)
    }
    assert.notEqual(inputs(root, { ...environment, COMPILE_PROBE: 'two' }, 'fixture-toolchain').key, original.key)
    writeFileSync(target, actual + '\n# changed source\n')
    assert.notEqual(inputs(root, environment, 'fixture-toolchain').key, original.key)
    writeFileSync(target, actual)
  }
})

// SQL 必须发布编译签收时的快照，不能在测量后自动归档新增的运行时清单。
test('SQL 编译快照在 mix test 后仍可精确恢复，测量后的目录会拒绝复用', () => {
  const root = mkdtempSync(path.join(os.tmpdir(), 'groupher-sql-cache-'))
  const api = path.join(root, 'backend/api')
  const env = { ...process.env, MIX_ENV: 'test', ERL_FLAGS: '+S 2:2' }
  const run = (...args) => execFileSync('mix', args, { cwd: api, env, encoding: 'utf8' })
  try {
    mkdirSync(path.join(api, 'lib'), { recursive: true })
    mkdirSync(path.join(api, 'test'))
    writeFileSync(path.join(api, 'mix.exs'), `defmodule CacheProbe.MixProject do
  use Mix.Project
  def project, do: [app: :groupher_server, version: "0.1.0"]
end
`)
    writeFileSync(path.join(api, 'lib/probe.ex'), 'defmodule CacheProbe do; def ok, do: true; end')
    writeFileSync(path.join(api, 'test/test_helper.exs'), 'ExUnit.start()')
    writeFileSync(path.join(api, 'test/probe_test.exs'), 'defmodule CacheProbeTest do; use ExUnit.Case; test "ok", do: assert(CacheProbe.ok()); end')
    writeFileSync(path.join(root, '.gitignore'), '_build/\n')
    execFileSync('git', ['init', '-q', root])
    assert.match(run('compile'), /Compiling 1 file/)
    const current = inputs(root, env)
    record(root, current)
    const { app } = cachePaths(root, 'test')
    const snapshot = path.join(root, 'compiled-snapshot')
    cpSync(app, snapshot, { recursive: true })
    run('test')
    assert.equal(restore(root, current), false, '测量新增清单使编译签收失效')
    cpSync(snapshot, app, { recursive: true })
    assert.equal(restore(root, current), true)
    assert.doesNotMatch(run('compile'), /Compiling/)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})
