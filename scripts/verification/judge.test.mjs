import { test, expect } from 'bun:test'
import { judge } from './judge.mjs'
import { freezePlan, binding, digest } from './plan.mjs'

const item = (key = 'case-1', options = {}) => ({
  key,
  targets: [],
  sampleRequired: false,
  ...options,
})
const producer = (options = {}) => ({
  producerId: 'unit',
  runner: 'exunit',
  side: 'candidate',
  shard: 1,
  required: true,
  cleanupRequired: false,
  maxRetries: 0,
  native: { workflow: 'local', run: 'local', job: 'unit', attempt: 1 },
  items: [item()],
  ...options,
})
const record = (options = {}) => ({
  key: 'case-1',
  status: 'passed',
  retry: 0,
  durationMs: 1,
  steps: [],
  sampleValid: true,
  ...options,
})
function fixture(producers = [producer()], options = {}) {
  const plan = freezePlan({
    version: 1,
    workspaceId: 'work',
    mode: 'workspace',
    source: 'local',
    scope: 'affected',
    baseCommit: 'a'.repeat(40),
    candidateCommit: 'b'.repeat(40),
    workspaceDigest: 'c'.repeat(64),
    policy: {},
    environment: {},
    tools: {},
    sampling: {},
    resources: [],
    producers,
    ...options,
  })
  const bind = binding(plan, 'run', 2)
  const reports = producers.map(({ producerId, runner, side, shard, native }) => ({
    ...bind,
    producerId,
    runner,
    side,
    shard,
    native,
    status: 'finished',
    exitCode: 0,
    cleanup: 'none',
    artifactDigest: 'd'.repeat(64),
    records: [record()],
  }))
  return {
    reports,
    run: (input = reports, options, identity = bind) => {
      const result = judge(plan, identity, input, options)
      expect(() => digest(result)).not.toThrow()
      return result
    },
  }
}

test('计划、执行、时效独立，空计划和纯观察计划不能通过', () => {
  const { run } = fixture()
  expect(run().verdict).toBe('passed')
  expect(run(undefined, { freshness: 'stale' })).toMatchObject({
    verdict: 'passed',
    freshness: 'stale',
  })
  for (const state of ['planned', 'running', 'cancelled', 'unknown']) {
    expect(run([], { state }).verdict).toBe(state === 'unknown' ? 'unknown' : 'incomplete')
  }
  expect(fixture([]).run().verdict).toBe('incomplete')
  expect(fixture([producer({ required: false })]).run().verdict).toBe('incomplete')
  expect(() => run(undefined, { state: 'other' })).toThrow()
  expect(() => run(undefined, { freshness: 'other' })).toThrow()
})

test('逐项拒绝异轮、异侧、异版本及原生身份，保留可信失败', () => {
  const {
    run,
    reports: [report],
  } = fixture()
  for (const change of [
    { workspaceId: 'else' },
    { verificationId: 'else' },
    { attempt: 1 },
    { planDigest: 'x' },
    { candidateCommit: 'x' },
    { baseCommit: 'x' },
    { workspaceDigest: 'x' },
    { side: 'baseline' },
    { shard: 2 },
    { runner: 'sql' },
    { native: { ...report.native, attempt: 2 } },
    { producerId: 'other' },
    { artifactDigest: 'bad' },
  ]) {
    expect(run([{ ...report, ...change }])).toMatchObject({
      verdict: 'unknown',
      counts: { completed: 0 },
    })
  }
  expect(run(undefined, {}, { ...report, workspaceId: 'else' }).verdict).toBe('unknown')
  expect(run(undefined, { untrusted: ['unit'], freshness: 'unknown' })).toMatchObject({
    verdict: 'unknown',
    counts: { completed: 0 },
  })
  const failure = { ...report, exitCode: 1 }
  expect(run([failure, { ...report, attempt: 1 }]).verdict).toBe('failed')
  expect(run([failure, failure]).verdict).toBe('failed')
  for (const other of [report, { ...report, artifactDigest: 'e'.repeat(64) }]) {
    expect(run([report, other])).toMatchObject({ verdict: 'unknown', counts: { completed: 0 } })
  }
})

test('参数实例保留基数，未消歧时不能按到达顺序匹配', () => {
  const {
    run,
    reports: [report],
  } = fixture([producer({ items: [item(), item()] })])
  expect(run()).toMatchObject({
    verdict: 'unknown',
    counts: { planned: 2, completed: 0 },
    missing: [{ key: 'case-1' }],
  })
  expect(run([{ ...report, records: [record(), record()] }])).toMatchObject({
    verdict: 'unknown',
    counts: { planned: 2, completed: 0 },
  })
  const unique = fixture([producer({ items: [item(), item('case-2')] })])
  expect(
    unique.run([{ ...unique.reports[0], records: [record(), record({ key: 'case-2' })] }]).counts
      .completed,
  ).toBe(2)
})

test('同量异名、额外终局失败和未知结果独立核对', () => {
  const {
    run,
    reports: [report],
  } = fixture()
  const extra = record({ key: 'other' })
  expect(run([{ ...report, records: [extra] }])).toMatchObject({
    verdict: 'incomplete',
    missing: [{ key: 'case-1' }],
    extra: [{ key: 'other' }],
  })
  for (const status of ['failed', 'unknown', 'skipped', 'excluded', 'cancelled']) {
    const result = run([
      { ...report, records: [record(), { ...extra, status, errorRef: 'err-1' }] },
    ])
    expect(result.counts.completed).toBe(1)
    expect(result.verdict).toBe(['failed', 'unknown'].includes(status) ? status : 'incomplete')
    if (status === 'failed')
      expect(result.failures).toMatchObject([{ key: 'other', errorRef: 'err-1' }])
  }
  expect(
    run([{ ...report, exitCode: 1, records: [record(), { ...extra, status: 'failed' }] }]),
  ).toMatchObject({ verdict: 'failed', counts: { completed: 1, accepted: 0 } })
  expect(run([{ ...report, exitCode: 1, records: [], reason: 'setup' }]).verdict).toBe('failed')
  expect(run([{ ...report, exitCode: null }]).verdict).toBe('unknown')
  expect(run([{ ...report, status: 'cancelled', exitCode: 1 }]).verdict).toBe('incomplete')
})

test('原生重试保留失败引用，拒绝缺号、越界、重复和成功后重试', () => {
  const {
    run,
    reports: [report],
  } = fixture([producer({ maxRetries: 1 })])
  const failed = record({ status: 'failed', errorRef: 'err-1' })
  const retry = record({ retry: 1 })
  const check = (records) => run([{ ...report, records }])
  const result = check([retry, failed])
  expect(result.verdict).toBe('passed')
  expect(result.runners[0].producers[0].executions[0].attempts).toMatchObject([
    { retry: 0, status: 'failed', errorRef: 'err-1' },
    { retry: 1, status: 'passed' },
  ])
  expect(check([failed, { ...retry, status: 'failed' }]).verdict).toBe('failed')
  for (const records of [
    [retry],
    [failed, failed],
    [record(), retry],
    [failed, { ...retry, retry: 2 }],
  ]) {
    expect(check(records).verdict).toBe('unknown')
  }
})

test('共享执行按目标核销，采样和清理独立检查', () => {
  const {
    run,
    reports: [report],
  } = fixture([
    producer({
      runner: 'system',
      cleanupRequired: true,
      items: [
        item('case-1', {
          sampleRequired: true,
          targets: [
            { id: 'a', steps: ['read'] },
            { id: 'b', steps: ['read', 'write'] },
          ],
        }),
      ],
    }),
  ])
  const check = (steps, cleanup = 'passed', sampleValid = true) =>
    run([{ ...report, cleanup, records: [record({ steps, sampleValid })] }])
  const partial = check(['read'])
  expect(partial.runners[0].producers[0].targets).toMatchObject([
    { passed: true },
    { passed: false, missingSteps: ['write'] },
  ])
  expect(partial.counts.completed).toBe(0)
  expect(check(['read', 'write']).counts.completed).toBe(1)
  expect(check(['read', 'write'], 'passed', false).verdict).toBe('incomplete')
  for (const cleanup of ['failed', 'pending', 'none'])
    expect(check(['read', 'write'], cleanup)).toMatchObject({
      verdict: 'incomplete',
      cleanupPending: true,
      counts: { completed: 1, accepted: 0 },
    })
  expect(fixture([producer({ runner: 'system', items: [] })]).run([]).verdict).toBe('failed')
})

test('缺分片、SQL 独立核销、System 阻塞及运行中强制失败', () => {
  const {
    run,
    reports: [unit, sql, system],
  } = fixture([
    producer(),
    producer({ producerId: 'sql', runner: 'sql' }),
    producer({ producerId: 'sys', runner: 'system' }),
  ])
  const blocked = { ...system, status: 'blocked', exitCode: null, reason: 'dirty', records: [] }
  const result = run([unit, blocked])
  expect(result.verdict).toBe('incomplete')
  expect(result.runners.map((r) => r.verdict)).toEqual(['passed', 'incomplete', 'incomplete'])
  expect(result.reasons).toContainEqual({
    producerId: 'sys',
    status: 'incomplete',
    code: 'blocked',
    reason: 'dirty',
  })
  expect(run([unit, { ...sql, exitCode: 1 }], { state: 'running' }).verdict).toBe('failed')
})

test('观察项单列，强制预算失败优先于未知证据', () => {
  const {
    run,
    reports: [unit, sql],
  } = fixture([producer(), producer({ producerId: 'sql', runner: 'sql', required: false })])
  for (const budget of ['warning', 'incomparable', 'failed']) {
    const result = run([unit, { ...sql, budget }])
    expect(result.verdict).toBe('passed')
    expect(result.warnings.length).toBe(1)
  }
  expect(
    run([
      { ...unit, budget: 'failed' },
      { ...sql, status: 'unknown' },
    ]).verdict,
  ).toBe('failed')
  expect(run([unit, { ...sql, status: 'unknown' }]).verdict).toBe('unknown')
})

test('明确的 System 缺口阻止整轮通过', () => {
  const result = fixture([producer()], { systemGaps: [{ id: 'unmapped' }] }).run()
  expect(result.verdict).toBe('failed')
  expect(result.failures).toContainEqual({ code: 'system-gap', status: 'failed', id: 'unmapped' })
})

test('漂移后保留独立清理证明，测试仍不可签收，缺报或重复回执继续阻塞', () => {
  const { reports, run } = fixture([producer({ cleanupRequired: true })])
  const options = { untrusted: ['unit'] }
  reports[0].cleanup = 'passed'
  const result = run(reports, options)
  expect(result.verdict).toBe('unknown')
  expect(result.counts.accepted).toBe(0)
  expect(result.cleanupPending).toBe(false)
  expect(run([], options).cleanupPending).toBe(true)
  expect(run([...reports, ...reports], options).cleanupPending).toBe(true)
  expect(run([{ ...reports[0], attempt: 42 }], options).cleanupPending).toBe(true)
  expect(run([{ ...reports[0], cleanup: 'pending' }], options).cleanupPending).toBe(true)
})
