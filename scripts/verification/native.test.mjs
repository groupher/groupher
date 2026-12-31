import registry from '../../scenarios/registry/comment.json' with { type: 'json' }
import { test, expect } from 'bun:test'
import { createHash } from 'node:crypto'
import {
  nativeKey,
  adaptNative,
  commentNativeFixture,
  commentFixture,
  commentSamples,
  vitestRecords,
} from './native.mjs'
import { freezePlan, binding } from './plan.mjs'
import { judge } from './judge.mjs'
import sqlSamples from '../../scenarios/sql-samples.json' with { type: 'json' }
import fixture from './fixtures/comment.json' with { type: 'json' }

test('评论分页四个生产者独立核销，缺分片时保留缺项', () => {
  const { input, reports } = commentFixture()
  const plan = freezePlan(input)
  const bind = binding(plan, 'fixture')
  const bound = reports.map((report) => ({ ...report, ...bind }))
  expect(judge(plan, bind, bound).verdict).toBe('passed')
  expect(judge(plan, bind, bound.slice(0, -1)).verdict).toBe('incomplete')
  expect(plan.producers[2].items).toHaveLength(9)
  expect(JSON.stringify(bound)).not.toContain('backend/api')
})

test('ExUnit 全名和模块区分身份，Vitest 重名保留基数与稳定实例', () => {
  const row = fixture.exunit
  expect(nativeKey('exunit', row)).not.toBe(nativeKey('exunit', { ...row, module: 'Other' }))
  expect(() => nativeKey('exunit', { ...row, file: '/private/path' })).toThrow()
  const file = { name: 'tests/a.test.ts', status: 'passed', assertionResults: [] }
  const testCase = { fullName: 'page case', status: 'passed' }
  file.assertionResults = [testCase, testCase]
  const read = () => vitestRecords({ testResults: [file] }, 'core')
  const duplicate = read()
  expect(duplicate).toHaveLength(2)
  expect(duplicate[0].key).toBe(duplicate[1].key)
  file.assertionResults = [
    { ...testCase, id: 'a' },
    { ...testCase, id: 'b' },
  ]
  const distinct = read()
  expect(distinct[0].key).not.toBe(distinct[1].key)
  file.assertionResults.reverse()
  expect(read()).toEqual(distinct.reverse())
  file.status = 'failed'
  file.assertionResults = []
  expect(read()[0].status).toBe('failed')
})

function scenario(runner, samples, changes = {}) {
  const producer = commentFixture().input.producers.find((p) => p.runner === runner)
  const context = {
    plan: 'plan',
    commit: 'a'.repeat(40),
    revision: 'rev',
    shard: fixture.system.key,
    shardIndex: 1,
    environment: 'local',
  }
  const report = {
    version: 1,
    plan: context.plan,
    commit: context.commit,
    revision: context.revision,
    check: runner,
    side: 'candidate',
    shard: runner === 'system' ? context.shard : 1,
    workflow: 'local',
    run: 'local',
    job: runner,
    attempt: '1',
    status: 0,
    durationMs: 3,
    samples,
    artifact: createHash('sha256').update(JSON.stringify(samples)).digest('hex'),
    cleanup: 'cleaned',
    environment: 'local',
    instanceId: 'instance',
    seedRun: 'sys-' + 'a'.repeat(24),
    ...changes,
  }
  return adaptNative(producer, report, context)
}

test('System 拒绝错分片、错版本、损坏摘要和重复步骤，独立提取尝试号', () => {
  const { key, steps } = fixture.system
  const sample = { key, status: 'passed', steps: steps.map((step) => ({ step, status: 'passed' })) }
  for (const changes of [
    { shard: 'other' },
    { revision: 'other' },
    { artifact: 'bad' },
    { commit: 'other' },
  ]) {
    expect(() => scenario('system', [sample], changes)).toThrow()
  }
  expect(() =>
    scenario('system', [{ ...sample, steps: [sample.steps[0], sample.steps[0]] }]),
  ).toThrow()
  expect(scenario('system', [sample], { attempt: '2' }).native.attempt).toBe(2)
  const partial = scenario('system', [{ ...sample, steps: sample.steps.slice(0, 1) }])
  expect(partial.records[0].steps).toEqual([steps[0]])
  expect(partial.records[0].status).toBe('failed')
  for (const changes of [
    { cleanup: 'failed' },
    { seedRun: 'bad' },
    { instanceId: '' },
    { environment: 'github' },
  ]) {
    expect(scenario('system', [sample], changes).records[0].status).toBe('failed')
  }
  expect(scenario('system', [], { status: 1, blocked: true }).status).toBe('blocked')
})

test('SQL 维度缺失、重复和采集失败不能抵扣其他窗口', () => {
  const key = fixture.sql[0]
  const dimensions = sqlSamples[key]
  const sample = {
    key,
    dimensions: dimensions[0],
    status: 'collected',
    metrics: { 'sql-count': 5 },
    unattributed: 0,
    errorCodes: [],
  }
  expect(scenario('sql', [sample]).records).toHaveLength(1)
  for (const samples of [
    [sample, sample],
    [{ ...sample, status: 'collection-failed' }],
    [{ ...sample, metrics: {} }],
    [{ ...sample, unattributed: 1 }],
    [{ ...sample, errorCodes: [400] }],
  ]) {
    expect(scenario('sql', samples).records.every((row) => !row.sampleValid)).toBe(true)
  }
  const windows = structuredClone(fixture.observations)
  expect(commentSamples(windows)).toBe(true)
  expect(commentSamples(windows.slice(1))).toBe(false)
  windows[0].pageSql.count = -1
  expect(commentSamples(windows)).toBe(false)
})

import failed from './fixtures/system-failed.json' with { type: 'json' }

test('原始分片保留失败步骤之前的进度和清理责任', () => {
  const { input, context } = commentNativeFixture()
  const report = adaptNative(input.producers[3], failed, context)
  expect(report.cleanup).toBe('failed')
  expect(report.records[0].steps).toEqual(['offset-guest'])
  expect(report.records[0].status).toBe('failed')
})

test('全部执行器拒绝未绑定上下文、错误版本和缺失原生摘要', () => {
  const { input, context, rawReports } = commentNativeFixture()
  for (const [index, raw] of rawReports.entries()) {
    const producer = input.producers[index]
    expect(() => adaptNative(producer, raw)).toThrow()
    for (const field of ['plan', 'commit', 'version', 'artifact']) {
      expect(() => adaptNative(producer, { ...raw, [field]: undefined }, context)).toThrow()
    }
  }
})

test('Vitest setup 失败可核验，禁止补造重试历史', () => {
  const { input, context, rawReports } = commentNativeFixture()
  const producer = { ...input.producers[1], runner: 'vitest', maxRetries: 1 }
  const file = { name: 'test/a.test.ts', status: 'failed', assertionResults: [] }
  const samples = vitestRecords({ testResults: [file] }, 'core')
  const verify = () =>
    adaptNative(
      producer,
      {
        ...rawReports[1],
        check: 'vitest',
        samples,
        artifact: createHash('sha256').update(JSON.stringify(samples)).digest('hex'),
      },
      context,
    )
  expect(verify().records[0].status).toBe('failed')
  file.status = 'passed'
  file.assertionResults = [{ fullName: 'case', status: 'passed', retryCount: 1 }]
  samples.splice(0, 1, ...vitestRecords({ testResults: [file] }, 'core'))
  expect(verify).toThrow()
})

test('固定的常规 SQL 发现范围匹配 Registry，深分页维持定时策略', () => {
  const row = registry.find((entry) => entry.id === 'comment.page')
  expect(fixture.sql).toEqual(
    row.checks.sql.cases
      .filter((key) => key !== 'deep-pagination')
      .map((key) => 'comment.page/' + key),
  )
  expect(row.checks.e2e.tests).toContain(fixture.system.key)
  const { input, rawReports, context } = commentNativeFixture()
  const sql = input.producers.find((p) => p.runner === 'sql')
  const report = rawReports.find((r) => r.check === 'sql')
  const rows = adaptNative(sql, report, context).records
  expect(rows.map((r) => r.key).sort()).toEqual(sql.items.map((i) => i.key).sort())
  expect(rows.every((r) => r.sampleValid)).toBe(true)
})

test('同版本下其他实例或 Seed 的报告不能替代本次 System 证据', () => {
  const { input, rawReports, context } = commentNativeFixture()
  for (const patch of [{ instanceId: 'other' }, { seedRun: 'sys-' + 'b'.repeat(24) }]) {
    const result = adaptNative(input.producers[3], { ...rawReports[3], ...patch }, context)
    expect(result.records[0].status).toBe('failed')
  }
})
