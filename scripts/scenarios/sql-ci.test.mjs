import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

import { incrementalSqlKeys, sqlCacheProjection, sqlShadow } from './sql-ci.mjs'

const digest = (value) => createHash('sha256').update(JSON.stringify(value)).digest('hex')
const source = 'backend/api/test/performance/ticket_test.exs'
const plan = {
  id: 'plan',
  baseline: 'base',
  candidate: 'head',
  files: [source],
  selected: {
    sql: {
      ticket: { source, expectedSamples: [{ size: 1 }] },
      post: {
        source: 'backend/api/test/performance/post_test.exs',
        expectedSamples: [{ size: 1 }],
      },
    },
  },
}
const samples = ['ticket', 'post'].map((key) => ({
  key,
  dimensions: { size: 1 },
  status: 'collected',
  caseDefinition: key,
  metrics: { 'sql-count': 3, 'duration-ms': 20 },
}))
const report = (side, rows = samples, extra = {}) => ({
  version: 1,
  check: 'sql',
  side,
  plan: 'plan',
  commit: plan[side],
  revision: plan[side],
  measurement: 'v1',
  toolchain: { beam: 'v1' },
  status: 0,
  samples: rows,
  artifact: digest(rows),
  ...extra,
})
const cache = (raw) => sqlCacheProjection({ ...raw, side: 'candidate' })

test('缓存逐样本对照fresh，耗时漂移不当作确定性漂移，查询数变化被检出', () => {
  const baseline = report('baseline')
  const duration = samples.map((sample) => ({
    ...sample,
    metrics: { ...sample.metrics, 'duration-ms': 999 },
  }))
  const hit = sqlShadow(plan, baseline, report('candidate'), cache(report('baseline', duration)))
  assert.equal(hit.cache.availableSamples, 2)
  assert.equal(hit.cache.driftSamples, 0)
  assert.equal(hit.cache.savedSeconds, 0)
  assert.equal(hit.cache.potentialSavedSeconds, null)
  const drift = duration.map((sample) => ({
    ...sample,
    metrics: { ...sample.metrics, 'sql-count': 4 },
  }))
  assert.equal(
    sqlShadow(plan, baseline, report('candidate'), cache(report('baseline', drift))).cache
      .driftSamples,
    2,
  )
})

test('跨版本、失败、摘要错误、缺样本和工具链漂移不构成缓存命中', () => {
  for (const raw of [
    report('baseline', samples, { commit: 'other' }),
    report('baseline', samples, { status: 1 }),
    report('baseline', samples, { artifact: 'bad' }),
    report('baseline', samples.slice(1)),
    report('baseline', samples, { toolchain: { beam: 'other' } }),
  ]) {
    assert.equal(
      sqlShadow(plan, report('baseline'), report('candidate'), cache(raw)).cacheValid,
      false,
    )
  }
  const missing = sqlShadow(plan, null, report('candidate'), null)
  assert.equal(missing.incremental.confusion, null)
})

test('局部原生测试变更作保守预测，未知路径全选；全量对照发现遗漏的变化', () => {
  assert.deepEqual(incrementalSqlKeys(plan).keys, ['ticket'])
  assert.deepEqual(incrementalSqlKeys({ ...plan, files: ['backend/api/lib/tickets.ex'] }).keys, [
    'ticket',
    'post',
  ])
  const changed = samples.map((sample) =>
    sample.key === 'post' ? { ...sample, metrics: { 'sql-count': 4 } } : sample,
  )
  const result = sqlShadow(plan, report('baseline'), report('candidate', changed), null)
  assert.equal(result.incremental.confusion.falseNegative, 1)
  assert.equal(result.incremental.confusion.falsePositive, 1)
})

test('阶段收据保留命令失败退出码，正式失败不会被观测器吞掉', () => {
  const directory = mkdtempSync(join(tmpdir(), 'sql-ci-'))
  try {
    const receipt = join(directory, 'timing.ndjson')
    const result = spawnSync(process.execPath, [
      'scripts/scenarios/sql-ci.mjs',
      'phase',
      receipt,
      'failed',
      '.',
      process.execPath,
      '-e',
      'process.exit(7)',
    ])
    assert.equal(result.status, 7)
    const row = JSON.parse(readFileSync(receipt, 'utf8'))
    assert.equal(row.status, 7)
    assert.ok(row.elapsedMs >= 0)
    assert.ok(row.started <= row.ended)
  } finally {
    rmSync(directory, { recursive: true })
  }
})

test('缓存发布使用candidate真实SHA且不包含样本变量或文档', () => {
  const projection = sqlCacheProjection(
    report(
      'candidate',
      samples.map((sample) => ({
        ...sample,
        variables: { secret: 'private-value' },
        document: 'private-document',
      })),
    ),
  )
  assert.equal(projection.context.commit, 'head')
  assert.equal(projection.context.side, 'candidate')
  assert.ok(!JSON.stringify(projection).includes('private-'))
  const incompatible = sqlShadow(
    plan,
    report('baseline'),
    report('candidate', samples, {
      measurement: 'changed',
    }),
    null,
  )
  assert.equal(incompatible.incremental.incomparableSamples, 2)
  assert.deepEqual(incompatible.incremental.confusion, {
    truePositive: 0,
    falsePositive: 0,
    falseNegative: 0,
    trueNegative: 0,
  })
})

test('额外、重复或空样本不进入全量对照，不会解引用缺失candidate', () => {
  for (const rows of [
    [...samples, samples[0]],
    [...samples, { ...samples[0], key: 'unknown' }],
    [...samples, null],
  ]) {
    const result = sqlShadow(plan, report('baseline', rows), report('candidate'), null)
    assert.equal(result.baselineValid, false)
    assert.equal(result.incremental.confusion, null)
    assert.deepEqual(result.rows, [])
  }
})
