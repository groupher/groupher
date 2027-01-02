import assert from 'node:assert/strict'
import { test } from 'node:test'
import { mkdirSync, writeFileSync, readFileSync, unlinkSync } from 'node:fs'
import { join } from 'node:path'
import { tempDir } from '../verification/test-fixtures.mjs'
import { pack } from './archive.mjs'
import { resolverBinding } from './relations.mjs'
import { daily, discoveryContext, historicalResolverFeedback } from './daily.mjs'

const source = 'lib/groupher_server_web/resolvers/widgets.ex'
const changed = ['backend/api/' + source]
const rows = [
  {
    file: 'test/business/widgets_test.exs',
    module: 'BusinessWidgets',
    name: 'test settings',
    status: 'passed',
    calls: ['GroupherServerWeb.Resolvers.Widgets.settings/3'],
  },
  {
    file: 'test/business/other_test.exs',
    module: 'OtherBusiness',
    name: 'test unrelated',
    status: 'passed',
    calls: [],
  },
]

function fixture(t) {
  const root = tempDir(t, 'resolver-feedback-')
  const api = join(root, 'backend/api')
  for (const directory of [
    'lib/groupher_server_web/resolvers',
    'test/business',
    'dev',
    'config',
    'priv',
    'scripts',
  ]) {
    mkdirSync(join(api, directory), { recursive: true })
  }
  for (const file of [
    'mix.exs',
    'mix.lock',
    '.tool-versions',
    'lib/helper.ex',
    source,
    'lib/groupher_server_web/resolvers/alert_wall.ex',
    'lib/groupher_server_web/resolvers/credentials.ex',
    ...rows.map((row) => row.file),
  ]) {
    writeFileSync(join(api, file), file)
  }
  const args = ['--seed', '42']
  const { snapshot, version } = discoveryContext(api, args)
  const archive = {
    version,
    shared: snapshot.shared,
    hashes: Object.fromEntries(snapshot.tests.map((file) => [file, snapshot.files[file]])),
    rows: structuredClone(rows),
    resolverBinding: resolverBinding(snapshot),
  }
  const path = join(root, '.playwright/testgraph/discovery.json')
  mkdirSync(join(root, '.playwright/testgraph'), { recursive: true })
  const publish = () => writeFileSync(path, pack(archive))
  publish()
  writeFileSync(join(api, source), 'defmodule Widgets do\n def settings, do: nil\nend')
  return { root, api, args, changed, archive, path, publish }
}

test('真实版本绑定的热档案将非同路径业务测试作为模块级反馈', (t) => {
  const options = fixture(t)
  const original = readFileSync(options.path, 'utf8')
  const result = historicalResolverFeedback(options)
  assert.equal(result.reason, 'verified-historical-calls')
  assert.equal(result.scope, 'resolver-module')
  assert.deepEqual(result.files, ['test/business/widgets_test.exs'])
  assert.equal(result.hits, 1)
  assert.equal(readFileSync(options.path, 'utf8'), original)
})

test('完整成功发布的真实格式档案可供下一次首轮反馈复用', async (t) => {
  const options = fixture(t)
  unlinkSync(options.path)
  writeFileSync(join(options.api, source), source)
  const mfa = 'GroupherServerWeb.Resolvers.Widgets.settings/3'
  const result = await daily({
    ...options,
    dir: join(options.root, '.playwright/testgraph'),
    full: true,
    changed: [],
    measureCost: false,
    auditDomains: false,
    auditMonitor: false,
    checkpoint: () => true,
    workspace: {
      workspaceId: 'resolver-fixture',
      baseCommit: 'a'.repeat(40),
      candidateCommit: 'b'.repeat(40),
      workspaceDigest: 'c'.repeat(64),
    },
    run: ({ path, trace, files }) => {
      const selected = rows
        .filter((row) => !files.length || files.includes(row.file))
        .map(({ calls, ...row }) => row)
      writeFileSync(
        path,
        [...selected, { suite: { run: 100 } }].map((row) => JSON.stringify(row)).join('\n'),
      )
      if (trace) {
        mkdirSync(trace, { recursive: true })
        const calls = [
          {
            module: 'GroupherServerWeb.Resolvers.Widgets',
            function: 'settings',
            arity: 3,
            count: 1,
            phase: 'test',
            kind: 'direct',
          },
        ]
        writeFileSync(
          join(trace, 'runtime.json'),
          JSON.stringify({
            targets: [
              'GroupherServerWeb.Resolvers.Widgets',
              'GroupherServerWeb.Resolvers.AlertWall',
              'GroupherServerWeb.Resolvers.Credentials',
            ],
            installed: [mfa],
            counters: { [mfa]: 1 },
            call_count: 1,
            dropped: 0,
            unattributed: 0,
            unknown: [],
            ambiguous: 0,
            ambiguous_calls: [],
            result: { total: selected.length, failures: 0 },
            unexecuted: [],
            tests: selected.map((row) => ({
              ...row,
              calls: row.file === rows[0].file ? calls : [],
            })),
          }),
        )
      }
      return 0
    },
  })
  assert.equal(result.exit, 0)
  assert.equal(result.trace.collected, 2)
  writeFileSync(join(options.api, source), 'new resolver body')
  assert.deepEqual(historicalResolverFeedback(options).files, ['test/business/widgets_test.exs'])
})

test('缺少新版本绑定或历史调用时不补造方法命中', (t) => {
  const options = fixture(t)
  delete options.archive.resolverBinding
  options.publish()
  assert.equal(historicalResolverFeedback(options).reason, 'resolver-baseline-mismatch')
  options.archive.resolverBinding = resolverBinding(
    discoveryContext(options.api, options.args).snapshot,
  )
  options.archive.rows[0].calls = []
  options.publish()
  assert.equal(historicalResolverFeedback(options).reason, 'no-resolver-hits')
})

test('共享输入的隐含漂移与未声明的另一个目标版本变化均拒绝', (t) => {
  const options = fixture(t)
  writeFileSync(join(options.api, 'lib/helper.ex'), 'changed before the current HEAD')
  assert.equal(historicalResolverFeedback(options).reason, 'resolver-baseline-mismatch')
  writeFileSync(join(options.api, 'lib/helper.ex'), 'lib/helper.ex')
  writeFileSync(
    join(options.api, 'lib/groupher_server_web/resolvers/credentials.ex'),
    'unreported change',
  )
  assert.equal(historicalResolverFeedback(options).reason, 'resolver-baseline-mismatch')
  assert.equal(
    historicalResolverFeedback({ ...options, changed: [...changed, 'backend/api/lib/helper.ex'] })
      .reason,
    'shared-api-input-change',
  )
})

test('接受已登记模块的 Elixir 匿名函数，拒绝不完整的内部名称', (t) => {
  const options = fixture(t)
  const prefix = 'GroupherServerWeb.Resolvers.Widgets.-content_author/3-fun-'
  options.archive.rows[0].calls = [prefix + '0-/3']
  options.publish()
  assert.equal(historicalResolverFeedback(options).reason, 'verified-historical-calls')
  options.archive.rows[0].calls = [prefix + 'x-/3']
  options.publish()
  assert.equal(historicalResolverFeedback(options).reason, 'invalid-resolver-identities')
})

test('测试文件、完整身份和历史调用的状态必须仍可核对', (t) => {
  const options = fixture(t)
  writeFileSync(join(options.api, rows[0].file), 'changed test body')
  assert.equal(historicalResolverFeedback(options).reason, 'test-input-change')
  writeFileSync(join(options.api, rows[0].file), rows[0].file)
  options.archive.rows.push(structuredClone(options.archive.rows[0]))
  options.publish()
  assert.equal(historicalResolverFeedback(options).reason, 'polluted')
  options.archive.rows.pop()
  options.archive.rows[0].status = 'excluded'
  options.publish()
  assert.equal(historicalResolverFeedback(options).reason, 'invalid-resolver-identities')
})

test('参数、环境、旧版本及损坏档案均安全拒绝', (t) => {
  const options = fixture(t)
  assert.equal(historicalResolverFeedback({ ...options, args: ['--seed', '43'] }).reason, 'version')
  const original = process.env.SCENARIO_RESOLVER_FEEDBACK
  process.env.SCENARIO_RESOLVER_FEEDBACK = 'different'
  try {
    assert.equal(historicalResolverFeedback(options).reason, 'version')
  } finally {
    if (original === undefined) delete process.env.SCENARIO_RESOLVER_FEEDBACK
    else process.env.SCENARIO_RESOLVER_FEEDBACK = original
  }
  options.archive.version = 'previous-schema-version'
  options.publish()
  assert.equal(historicalResolverFeedback(options).reason, 'version')
  writeFileSync(options.path, '{broken')
  assert.equal(historicalResolverFeedback(options).reason, 'polluted')
})
