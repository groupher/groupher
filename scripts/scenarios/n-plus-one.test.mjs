import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import test from 'node:test'

import { detectNPlusOne } from './n-plus-one.mjs'
import { markdown, summarize } from './summary.mjs'

const dimensions = (size) => ({
  size,
  fixture: 'n-plus-one-v1',
  scalePath: 'ids',
  identity: 'guest',
})
const row = (fingerprint, count, distinctBindings = count) => ({
  source: 'users',
  verb: 'SELECT',
  fingerprint,
  count,
  distinctBindings,
})
const sample = (size, repeatedQueries) => ({
  key: 'page',
  operation: 'Page',
  status: 'collected',
  document: 'doc',
  fields: ['entries'],
  dimensions: dimensions(size),
  caseDefinition: 'fixture',
  variables: { ids: { count: size }, filter: 'scalar' },
  scaling: { records: size, path: ['ids'], inputProof: 'proof' },
  metrics: {
    'sql-count': repeatedQueries.reduce((sum, entry) => sum + entry.count, 0),
    'select-count': repeatedQueries
      .filter((entry) => entry.verb === 'SELECT')
      .reduce((sum, entry) => sum + entry.count, 0),
  },
  repeatedQueries,
})
const evaluate = (before, after) =>
  detectNPlusOne({ samples: [before, after] }, 'page', dimensions(1), dimensions(20))
test('bounded and fixed repeated SQL', () => {
  assert.equal(
    evaluate(sample(1, [row('a', 1)]), sample(20, [row('a', 1)])).classification,
    'bounded',
  )
  assert.equal(
    evaluate(sample(1, [row('a', 3)]), sample(20, [row('a', 3)])).classification,
    'repeated',
  )
})
test('detects multiple fingerprints even with unchanged total', () => {
  const r = evaluate(
    sample(1, [row('a', 1), row('b', 20)]),
    sample(20, [row('a', 20), row('b', 1)]),
  )
  assert.deepEqual(r.sql, [21, 21])
  assert.equal(r.classification, 'high-confidence-n-plus-one')
  assert.equal(
    evaluate(sample(1, [row('a', 2)]), sample(20, [row('a', 40)])).classification,
    'high-confidence-n-plus-one',
  )
  assert.equal(
    evaluate(sample(1, [row('a', 1, null)]), sample(20, [row('a', 20, null)])).classification,
    'suspected-n-plus-one',
  )
})
test('requires matching fixture, actual variable proof and document', () => {
  const a = sample(1, [row('a', 1)])
  for (const patch of [
    { document: 'other' },
    { fields: ['other'] },
    { scaling: { ...a.scaling, records: 20, inputProof: 'other' } },
    { variables: { ids: { count: 20 }, filter: 'integer' } },
    { caseDefinition: 'other' },
  ]) {
    assert.equal(
      evaluate(a, { ...sample(20, [row('a', 20)]), ...patch }).classification,
      'incomparable',
    )
  }
  assert.equal(
    evaluate(a, { ...sample(20, [row('a', 20)]), status: 'collection-failed' }).classification,
    'collection-failed',
  )
  assert.equal(
    detectNPlusOne({ samples: [a] }, 'page', dimensions(1), dimensions(20)).classification,
    'missing',
  )
})

test('batch splitting is accepted only by a specific explained rule', () => {
  const a = sample(1, [row('a', 1)])
  const b = sample(20, [row('a', 2)])
  assert.equal(evaluate(a, b).classification, 'growth-review')
  const classified = detectNPlusOne({ samples: [a, b] }, 'page', dimensions(1), dimensions(20), [
    {
      source: 'users',
      verb: 'SELECT',
      fingerprint: 'a',
      batchSize: 10,
      fixedExecutions: 0,
      reason: 'test batch size',
    },
  ])
  assert.equal(classified.classification, 'expected-batch')
})

test('identity, fixture, scale path and aggregate integrity must match', () => {
  const a = sample(1, [row('a', 1)])
  const b = sample(20, [row('a', 20)])
  for (const patch of [
    { identity: 'signed-in' },
    { fixture: 'other-fixture' },
    { scalePath: 'other' },
  ]) {
    const changed = { ...b, dimensions: { ...b.dimensions, ...patch } }
    assert.equal(
      detectNPlusOne({ samples: [a, changed] }, 'page', a.dimensions, changed.dimensions)
        .classification,
      'incomparable',
    )
  }
  const invalid = { ...b, repeatedQueries: [row('a', 20, 21)] }
  assert.equal(evaluate(a, invalid).classification, 'collection-failed')
})

test('WITH 线性增长和条件性 SELECT 增长均需复核，不推断未知读写类型', () => {
  const cte = (n) => ({ ...row('cte', n), verb: 'WITH' })
  const r = evaluate(sample(1, [cte(1)]), sample(20, [cte(20)]))
  assert.deepEqual(r.selects, [0, 0])
  assert.equal(r.classification, 'growth-review')
  assert.match(r.fingerprints[0].note, /未确认读写类型/)
  assert.equal(
    evaluate(sample(1, [row('conditional', 1)]), sample(20, [row('conditional', 10)]))
      .classification,
    'growth-review',
  )
})

test('摘要展示同源净量、指纹替换和固定重复，净量持平不能压掉线性增长', () => {
  const before = sample(1, [
    row('old', 3),
    row('linear', 1),
    row('offset', 20),
    row('fixed', 2, 1),
    row('quiet', 1),
  ])
  const after = sample(20, [
    row('replacement', 3),
    row('linear', 20),
    row('offset', 1),
    row('fixed', 2, 1),
    row('quiet', 1),
  ])
  const r = evaluate(before, after)
  assert.equal(r.classification, 'high-confidence-n-plus-one')
  assert.deepEqual(r.sources[0], {
    source: 'users',
    verb: 'SELECT',
    counts: [27, 27],
    delta: 0,
    increases: 22,
    decreases: 22,
    fixedRepeated: 1,
    possibleShapeChange: true,
  })
  const out = markdown({
    byCheck: {
      sql: {
        status: 'collected',
        baselineStatus: 'reference-missing',
        durationMs: {},
        nPlusOne: [r],
        comparisons: [],
        approved: [],
        proposed: [],
        units: [],
      },
    },
    changes: [],
    errors: [],
  })
  assert.match(out, /总量 27 → 27（净增 0） · 可能的查询形态变化，待核实/)
  assert.match(out, /old.*执行 3 → 0（-3）/)
  assert.match(out, /replacement.*执行 0 → 3（\+3）/)
  assert.match(out, /linear.*执行 1 → 20（\+19）.*参数组合 1 → 20/)
  assert.match(out, /固定重复查询/)
  assert.match(out, /fixed.*执行 2 → 2/)
  assert.doesNotMatch(out, /quiet/)
})

const digest = (value) => createHash('sha256').update(JSON.stringify(value)).digest('hex')
function summarized(before, after, expectedBatches = []) {
  const payload = {
    version: 1,
    baseline: 'base',
    candidate: 'head',
    files: [],
    selected: {
      sql: { page: { expectedSamples: [dimensions(1), dimensions(20)] } },
    },
  }
  const plan = { ...payload, id: digest(payload) }
  const samples = [before, after]
  const policy = {
    budgets: ['sql-count', 'select-count'].map((metric) => ({
      check: 'sql',
      key: 'page',
      metric,
      comparison: 'scaling',
      mode: 'report',
      from: dimensions(1),
      dimensions: dimensions(20),
      limit: 0,
      expectedBatches,
      triggers: [],
      owner: 'CMS',
      source: '测试',
    })),
    exceptions: [],
  }
  const result = summarize({
    plan,
    reports: [
      {
        version: 1,
        plan: plan.id,
        commit: plan.candidate,
        side: 'candidate',
        check: 'sql',
        run: 'local',
        status: 0,
        samples,
        artifact: digest(samples),
      },
    ],
    approved: policy,
    proposed: policy,
    identity: { run: 'local' },
    date: '2026-12-21',
  })
  return {
    classification: result.byCheck.sql.nPlusOne[0].classification,
    budgets: result.byCheck.sql.proposed.map((rule) => rule.status),
    blocking: result.blocking,
  }
}

test('跨规模两侧必须各自具有有效查询和用例证据', () => {
  const before = sample(1, [row('a', 1)])
  const after = sample(20, [row('a', 1)])
  const healthy = {
    classification: 'bounded',
    budgets: ['within-budget', 'within-budget'],
    blocking: false,
  }
  const incomparable = {
    classification: 'incomparable',
    budgets: ['incomparable', 'incomparable'],
    blocking: true,
  }
  assert.deepEqual(summarized(before, after), healthy)
  // 实际采集的 fragment spread 路径也属于有效证据。
  const fields = ['Page.entries....CommonFields', 'CommonFields.__typename']
  assert.deepEqual(summarized({ ...before, fields }, { ...after, fields }), healthy)
  for (const field of ['operation', 'document', 'caseDefinition', 'fields']) {
    const values = [undefined, null, '', ' ', 42, {}, []]
    if (field === 'fields')
      values.push([''], [' '], [null], [42], ['Page..entries'], ['Page.entries\n'])
    for (const value of values) {
      const without = (sample) => {
        const changed = { ...sample }
        if (value === undefined) delete changed[field]
        else changed[field] = value
        return changed
      }
      for (const [a, b] of [
        [without(before), after],
        [before, without(after)],
        [without(before), without(after)],
      ]) {
        assert.deepEqual(summarized(a, b), incomparable, `${field} ${JSON.stringify(value)}`)
      }
    }
  }
})

test('多个单次指纹的未解释 SQL 净增长应提示复核，数值风险不阻断', () => {
  const stable = Array.from({ length: 9 }, (_, i) => row(`stable-${i}`, 1))
  const extra = Array.from({ length: 19 }, (_, i) => row(`extra-${i}`, 1))
  const before = sample(1, stable)
  const after = sample(20, [...stable, ...extra])
  assert.deepEqual(summarized(before, after), {
    classification: 'growth-review',
    budgets: ['new-regression', 'new-regression'],
    blocking: false,
  })
  assert.equal(
    summarized(sample(1, [row('fixed', 2)]), sample(20, [row('fixed', 2), ...extra]))
      .classification,
    'growth-review',
  )
})

test('多指纹兜底保留固定重复、替换、合法批处理及高优先级线性告警', () => {
  const batch = {
    source: 'users',
    verb: 'SELECT',
    fingerprint: 'batch',
    batchSize: 10,
    fixedExecutions: 0,
    reason: '测试',
  }
  const before = sample(1, [row('batch', 1), row('old', 1)])
  const after = sample(20, [row('batch', 2), row('new', 1)])
  assert.equal(
    summarized(sample(1, [row('old', 1)]), sample(20, [row('new', 1)])).classification,
    'bounded',
  )
  assert.equal(
    summarized(sample(1, [row('fixed', 2)]), sample(20, [row('fixed', 2)])).classification,
    'repeated',
  )
  assert.deepEqual(summarized(before, after, [batch]), {
    classification: 'expected-batch',
    budgets: ['new-regression', 'new-regression'],
    blocking: false,
  })
  assert.equal(
    summarized(before, sample(20, [...after.repeatedQueries, row('extra', 1)]), [batch])
      .classification,
    'growth-review',
  )
  assert.equal(
    summarized(
      sample(1, [row('linear', 1), row('offset', 20)]),
      sample(20, [row('linear', 20), row('offset', 1)]),
    ).classification,
    'high-confidence-n-plus-one',
  )
})
