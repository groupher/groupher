import assert from 'node:assert/strict'
import test from 'node:test'
import { createHash } from 'node:crypto'

import { baselineSqlPlan, reconcileBaselineSql } from './baseline-sql.mjs'
import { markdown, summarize } from './summary.mjs'

const digest = (value) => createHash('sha256').update(JSON.stringify(value)).digest('hex')
const identity = { run: 'local', attempt: '1', workflow: 'local', job: 'sql' }
const scale = (size) => ({ size, fixture: 'v1', scalePath: 'ids', identity: 'guest' })
const existing = 'comment.page/author-scaling'
const added = 'comment.page/selection-scaling'
const definition = (source, expectedSamples) => ({ source, expectedSamples })
const definitions = new Map([
  [existing, definition('backend/api/test/performance/comments/page_test.exs', [{ size: 10 }])],
  [
    added,
    definition('backend/api/test/performance/graphql/n_plus_one_test.exs', [scale(1), scale(20)]),
  ],
])
const payload = {
  version: 1,
  baseline: 'base',
  candidate: 'head',
  revision: 'head',
  files: [],
  scenarios: { 'comment.page': { sql: [existing, added] } },
  selected: { sql: Object.fromEntries(definitions) },
}
const plan = { ...payload, id: digest(payload) }
const old = new Map([[existing, definitions.get(existing)]])
const sample = (key, dimensions, count) => ({
  key,
  dimensions,
  status: 'collected',
  caseDefinition: 'case',
  document: 'doc',
  operation: 'Page',
  fields: ['entries'],
  variables: {},
  metrics: { 'sql-count': count, 'select-count': count },
})
const scaled = (size, count) => ({
  ...sample(added, scale(size), count),
  variables: { ids: { count: size } },
  scaling: { path: ['ids'], records: size, inputProof: 'proof' },
  repeatedQueries: [
    { source: 'users', verb: 'SELECT', fingerprint: 'author', count, distinctBindings: count },
  ],
})
const artifact = (side, execution, samples, extra = {}) => ({
  version: 1,
  side,
  check: 'sql',
  plan: execution.id,
  commit: execution[side],
  revision: execution[side],
  ...identity,
  status: 0,
  measurement: 'same',
  toolchain: {},
  samples,
  artifact: digest(samples),
  ...extra,
})
const policy = { budgets: [], exceptions: [] }
const report = (baseline, candidate, extra = {}) =>
  summarize({
    plan,
    reports: [candidate, ...(baseline ? [baseline] : [])],
    approved: policy,
    proposed: policy,
    identity,
    date: '2026-12-21',
    provenance: 'candidate-observation',
    ...extra,
  })

test('旧目标分支缺新增 case，保留已有样本且标明真实执行子计划', () => {
  const { executionPlan, unavailableCases } = baselineSqlPlan(plan, old)
  assert.deepEqual(unavailableCases, [added])
  assert.deepEqual(Object.keys(executionPlan.selected.sql), [existing])
  assert.deepEqual(executionPlan.scenarios['comment.page'].sql, [existing])
  assert.notEqual(executionPlan.id, plan.id)
  assert.equal(plan.selected.sql[added].source, definitions.get(added).source)

  const raw = artifact('baseline', executionPlan, [sample(existing, { size: 10 }, 7)])
  const baseline = reconcileBaselineSql(plan, old, raw, identity)
  assert.equal(baseline.plan, plan.id)
  assert.equal(baseline.baselineExecution.plan, executionPlan.id)
  assert.equal(baseline.artifact, raw.artifact)
  assert.deepEqual(baseline.samples, raw.samples)
  const candidate = artifact('candidate', plan, [
    sample(existing, { size: 10 }, 7),
    scaled(1, 1),
    scaled(20, 1),
  ])
  const summary = report(baseline, candidate)
  assert.equal(summary.blocking, false)
  assert.equal(summary.provenance, 'candidate-observation')
  assert.deepEqual(summary.policySources, { approved: 'base', proposed: 'head' })
  assert.equal(summary.byCheck.sql.comparisons[0].status, 'compared')
  assert.ok(
    summary.byCheck.sql.comparisons.slice(1).every((row) => row.reason === 'reference-missing'),
  )
  assert.match(markdown(summary), /候选汇总器首次接入观测/)
  assert.match(markdown(summary), /未登记 case：comment.page\/selection-scaling/)

  const changed = report({ ...baseline, measurement: 'old' }, candidate)
  assert.equal(changed.byCheck.sql.comparisons[0].reason, 'measurement-mismatch')
  const failed = report({ ...baseline, status: 1 }, candidate)
  assert.equal(failed.byCheck.sql.baselineStatus, 'baseline-failed')
  assert.ok(failed.byCheck.sql.comparisons.every((row) => row.reason === 'baseline-failed'))
  assert.throws(
    () => reconcileBaselineSql(plan, old, { ...raw, plan: plan.id }, identity),
    /不匹配/,
  )
  assert.throws(
    () => reconcileBaselineSql(plan, old, { ...raw, artifact: 'bad' }, identity),
    /不匹配/,
  )
  assert.throws(
    () =>
      reconcileBaselineSql(
        plan,
        old,
        artifact('baseline', executionPlan, [scaled(1, 1)]),
        identity,
      ),
    /不匹配/,
  )
})

test('后续正常路径保留原计划与原始报告；重命名采用目标版本定义', () => {
  const { executionPlan, unavailableCases } = baselineSqlPlan(plan, definitions)
  assert.equal(executionPlan, plan)
  assert.deepEqual(unavailableCases, [])
  const raw = artifact('baseline', plan, [
    sample(existing, { size: 10 }, 7),
    scaled(1, 1),
    scaled(20, 1),
  ])
  assert.equal(reconcileBaselineSql(plan, definitions, raw, identity), raw)
  const moved = new Map(definitions)
  moved.set(existing, definition('old/page_test.exs', [{ size: 5 }]))
  const derived = baselineSqlPlan(plan, moved).executionPlan
  assert.equal(derived.selected.sql[existing].source, 'old/page_test.exs')
  assert.deepEqual(derived.selected.sql[existing].expectedSamples, [{ size: 5 }])
})

test('观察报告数值风险不阻断，真实完整性失败仍阻断', () => {
  const oldCase = sample(existing, { size: 10 }, 7)
  const small = scaled(1, 1)
  const large = scaled(20, 20)
  for (const count of [1, 20]) {
    const result = report(
      undefined,
      artifact('candidate', plan, [oldCase, small, scaled(20, count)]),
    )
    assert.equal(result.blocking, false)
    assert.equal(
      result.byCheck.sql.nPlusOne[0].classification,
      count === 1 ? 'bounded' : 'high-confidence-n-plus-one',
    )
  }
  for (const [samples, expected, status] of [
    [[oldCase, small], 'missing', 0],
    [[oldCase, small, { ...large, status: 'collection-failed' }], 'collection-failed', 0],
    [[oldCase, small, { ...large, status: 'execution-failed' }], 'execution-failed', 0],
    [[oldCase, small, { ...large, document: 'different' }], 'incomparable', 0],
    [[oldCase, small, large], 'execution-failed', 1],
  ]) {
    const result = report(undefined, artifact('candidate', plan, samples, { status }))
    assert.equal(result.blocking, true)
    assert.equal(result.byCheck.sql.nPlusOne[0].classification, expected)
  }
})
