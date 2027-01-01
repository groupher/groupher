import { tempDir } from './test-fixtures.mjs'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { execFileSync } from 'node:child_process'
import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { seal } from '../testgraph/core.mjs'
import { identity } from '../resolver-precision/multi/select.mjs'
import { assertPlan, binding, digest } from './plan.mjs'
import { nativeKey } from './native.mjs'
import { feedbackTestGraph, planTestGraph } from './testgraph.mjs'
import { scope } from '../verify-affected.mjs'

const row = (name, env = 'local', params = null) => ({
  env,
  file: 'test/' + name + '_test.exs',
  module: 'Case',
  name: 'test read',
  params,
})
const a = row('a')
const sibling = row('a', 'local', { id: 1 })
const b = row('b')
const c = row('c')
const d = row('d')
const other = row('a', 'ci')
const file = ({ env, file }) => ({ env, file })

function fixture(modify = () => {}) {
  const tests = [a, sibling, b, c, d, other]
  const paths = ['lib/a.ex', 'lib/b.ex'].map((path) => ({ before: path, after: path }))
  const input = {
    base: digest('base'),
    head: digest('head'),
    step: 2,
    tests,
    paths,
    changes: paths.map((path) => ({ ...path, nodes: [path.before], complete: true })),
    before: [['query', paths[0].before]],
    after: [['query', paths[1].before]],
    bindings: tests.map((test, i) => ({ test, nodes: [i === 0 ? 'query' : 'other'] })),
    required: [c, c],
    proof: { inventory: true, patch: true, graph: true, bindings: true, contracts: true },
    native: { base: digest('base'), head: digest('head'), complete: true, files: [file(b)] },
  }
  modify(input)
  const envelope = seal(input, digest('version'))
  const current = {
    expected: { schema: 1, version: envelope.version, digest: envelope.digest },
    tests: structuredClone(input.tests),
    required: structuredClone(input.required),
    workspace: {
      workspaceId: 'work',
      baseCommit: 'a'.repeat(40),
      candidateCommit: 'b'.repeat(40),
      workspaceDigest: digest('workspace'),
    },
  }
  return { envelope, current }
}

test('双文件 xref 旧新边、原生 stale 与必测并集按环境整文件展开', () => {
  const { envelope, current } = fixture()
  const { plan, decision } = planTestGraph(envelope, current)
  assertPlan(plan)
  assert.equal(plan.scope, 'affected')
  assert.deepEqual(decision.tests, [a, sibling, b, c])
  assert.deepEqual(decision.first, decision.files)
  assert.deepEqual(decision.native, [file(b)])
  assert.ok(decision.impacted.includes('lib/a.ex'))
  assert.ok(decision.impacted.includes('lib/b.ex'))
  assert.ok(decision.reasons[identity(a)].includes('static:query'))
  assert.ok(decision.reasons[identity(b)].includes('native'))
  assert.ok(decision.reasons[identity(c)].includes('required'))
  assert.equal(
    plan.producers[0].items[0].key,
    nativeKey('exunit', {
      ...a,
      file: 'backend/api/' + a.file,
    }),
  )
  assert.equal(new Set(plan.producers[0].selection.adopted).size, 4)
  const both = fixture((input) => input.required.push(other))
  const multi = planTestGraph(both.envelope, both.current)
  assert.equal(multi.plan.producers.length, 2)
  assert.deepEqual(multi.decision.tests, [a, sibling, b, c, other])
})

test('历史正命中只影响首批，失效历史不缩小原生范围', () => {
  const baseline = fixture()
  const initial = planTestGraph(baseline.envelope, baseline.current)
  for (const step of [1, 2]) {
    const { envelope, current } = fixture((input) => {
      input.history = {
        base: input.base,
        step,
        complete: true,
        hits: [
          { test: a, nodes: ['query'] },
          { test: d, nodes: ['query'] },
        ],
      }
    })
    const { decision } = planTestGraph(envelope, current)
    assert.deepEqual(decision.tests, initial.decision.tests)
    if (step === 1) assert.deepEqual(decision.first, [file(a)])
    else assert.ok(decision.invalidations.length)
  }
})

test('缺原生范围、混合未知及失效封套均回退当前完整清单', () => {
  for (const modify of [
    (input) => {
      delete input.native
    },
    (input) => {
      input.changes[1].unknown = true
    },
    (input) => {
      input.proof.bindings = false
    },
    (input) => {
      input.native.head = digest('old')
    },
  ]) {
    const { envelope, current } = fixture(modify)
    const { decision, plan } = planTestGraph(envelope, current)
    assert.equal(plan.scope, 'full')
    assert.ok(decision.unknown.length)
    assert.deepEqual(decision.tests, current.tests)
    assert.deepEqual(decision.first, decision.files)
  }
  const { envelope, current } = fixture()
  assert.equal(planTestGraph(envelope, { ...current, required: [d] }).plan.scope, 'full')
  assert.equal(planTestGraph({ ...envelope, digest: digest('bad') }, current).plan.scope, 'full')
  current.expected.version = digest('new')
  current.tests = [b, c, d]
  const { decision } = planTestGraph(envelope, current)
  assert.deepEqual(decision.tests, current.tests)
  assert.ok(decision.requiresFull)
  assert.throws(() => planTestGraph(envelope, { ...current, tests: [a, a] }), /重复/)
})

test('必测缺失保留合同缺口，不能凭全量签收', () => {
  const { envelope, current } = fixture((input) => input.required.push(row('missing')))
  const { plan } = planTestGraph(envelope, current)
  assert.equal(plan.scope, 'full')
  assert.equal(plan.systemGaps.length, 1)
  assert.equal(feedbackTestGraph(plan, current, 'run', []).verdict, 'failed')
})

test('首批即使全部通过也只报告进度，保留额外失败及失效', () => {
  const { envelope, current } = fixture()
  const { plan } = planTestGraph(envelope, current)
  const [producer] = plan.producers
  const { producerId, runner, shard, side, native } = producer
  const report = {
    ...binding(plan, 'run'),
    producerId,
    runner,
    shard,
    side,
    native,
    status: 'finished',
    exitCode: 0,
    cleanup: 'passed',
    artifactDigest: digest('report'),
    records: producer.items.map(({ key }) => ({
      key,
      status: 'passed',
      retry: 0,
      durationMs: 1,
      steps: [],
      sampleValid: true,
    })),
  }
  const read = () => feedbackTestGraph(plan, current, 'run', [report])
  assert.equal(read().verdict, 'incomplete')
  assert.equal(read().completed, 4)
  assert.equal('accepted' in read(), false)
  const key = nativeKey('exunit', { ...d, file: 'backend/api/' + d.file })
  report.records.push({ ...report.records[0], key, status: 'failed' })
  assert.equal(read().verdict, 'failed')
  assert.equal(read().extra[0].key, key)
  assert.equal(read().failures[0].key, key)
  current.workspace.workspaceDigest = digest('new')
  assert.equal(read().freshness, 'stale')
  assert.equal(read().completed, 0)
  assert.equal(read().failures[0].key, key)
  assert.equal(read().verdict, 'failed')
  report.records.pop()
  assert.equal(read().verdict, 'unknown')
})

test('显式入口独立，默认 verify:affected 仍使用原生范围', (t) => {
  const { envelope, current } = fixture()
  const script = fileURLToPath(new URL('./testgraph.mjs', import.meta.url))
  const dir = tempDir(t, 'testgraph-planner-')
  const args = [
    'plan',
    ...[envelope, current].map((value, index) => {
      const path = join(dir, index + '.json')
      writeFileSync(path, JSON.stringify(value))
      return path
    }),
  ]
  const output = execFileSync(process.execPath, [script, ...args], { encoding: 'utf8' })
  assert.deepEqual(JSON.parse(output), planTestGraph(envelope, current))
  assert.deepEqual(scope(['backend/api/lib/a.ex']), { frontend: false, backend: 'stale' })
  assert.equal(scope(['backend/api/test/support/a.ex']).backend, 'full')
})
