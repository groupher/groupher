import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { test } from 'node:test'

import type { VerificationDetail } from '../../shared/verification.ts'
import { impact } from './impact.ts'
import { verification } from './verification.ts'

const digest = (text: string) => createHash('sha256').update(text).digest('hex')
const ref = (_type: string, key: string) => digest(key)
const name = 'lib/private.ex'
const file = 'backend/api/' + name
function fixture() {
  return {
    compiledFiles: [name],
    plan: {
      changes: 1,
      files: [{ pathDigest: digest(file), working: true, committed: false }],
      producers: [
        {
          runner: 'exunit',
          producerId: 'exunit',
          items: [
            { key: 'exunit:' + digest('case'), targets: [{ id: 'comment.page' }] },
            { key: 'ignore /private/token', targets: [{ id: 'ignore /private/token' }] },
          ],
          selection: {
            invocation: 'selected',
            discovered: ['a', 'b'],
            adopted: ['a', 'b'],
            current: { selected: ['a'], expected: ['a', 'b'], unknown: ['missing'] },
            candidate: { selected: ['a'], expected: ['a'], unknown: [] },
            added: [],
            removed: ['b'],
            retained: ['a'],
          },
        },
      ],
    },
    snapshot: {
      state: 'running',
      counts: { planned: 2, completed: 0, accepted: 0 },
      timeline: {
        metrics: { compile: { compiledFiles: 1 } },
        compiled: [digest(JSON.stringify(name))],
      },
      runners: [],
      failures: [],
      reasons: [],
      missing: [],
      extra: [],
      activity: { progress: [], gaps: [], conflicts: [], timedOut: [] },
    },
  } as unknown as VerificationDetail
}

test('只匹配登记路径，编译摘要使用 API 相对路径，文件引用可再次展开', () => {
  const detail = fixture()
  const result = impact(detail, { file }, ref)
  const change = result.summary.file as { entryId: string; compiled: boolean }
  assert.equal(change.compiled, true)
  assert.ok(!JSON.stringify(result).includes(name))
  assert.equal(impact(detail, { entryId: change.entryId }, ref).items?.[0].compiled, true)
  for (const invalid of ['/private.ex', '../' + file, 'backend/api/other.ex', './' + file]) {
    assert.equal(impact(detail, { file: invalid }, ref).error, 'no_data')
  }
  assert.equal(
    impact(detail, { entryId: change.entryId }, (type, key) => ref(type, 'next' + key)).error,
    'unauthorized',
  )
})

test('回退与业务归属来自计划，按验证引用展开有限路径', () => {
  const detail = fixture()
  const result = impact(detail, {}, ref)
  assert.equal(result.summary.fallback, 1)
  assert.equal(result.summary.indexFreshness, 'unknown')
  assert.equal(result.items?.[1].reason, 'fallback')
  assert.ok(!JSON.stringify(result).includes('ignore'))
  const entryId = verification(detail, { runner: 'exunit', businessId: 'comment.page' }, ref)
    .items?.[0].entryId as string
  const row = impact(detail, { entryId, depth: 10 }, ref).items?.[0]
  assert.deepEqual(row?.path, [entryId, 'comment.page'])
  assert.equal(row?.observed, false)
  assert.equal(impact(detail, { entryId, depth: 0 }, ref).items?.[0].path, undefined)
  assert.equal(impact(detail, { entryId: 'foreign' }, ref).error, 'unauthorized')
})

test('缺报告时实际未知，重复实例与重试分别计数，MCP 不泄露原生键', () => {
  const detail = fixture()
  const source = detail.plan.producers[0]
  const selection = source.selection!
  const secret = '/private/token'
  selection.adopted = [secret, secret, 'failed']
  source.items[0].key = secret
  const summary = () => impact(detail, {}, ref).summary
  assert.equal(summary().actual, null)
  const attempt = { retry: 0, status: 'failed', durationMs: 1, steps: [], sampleValid: false }
  const execution = {
    key: secret,
    accepted: false,
    completed: false,
    extra: false,
    attempts: [attempt],
  }
  const outside = { ...execution, key: 'outside', extra: true, attempts: [attempt] }
  detail.snapshot.runners = [
    {
      runner: 'exunit',
      counts: detail.snapshot.counts,
      verdict: 'failed',
      producers: [
        {
          producerId: source.producerId,
          required: true,
          side: 'candidate',
          shard: 1,
          counts: detail.snapshot.counts,
          verdict: 'failed',
          cleanup: 'none',
          cleanupRequired: false,
          targets: [],
          executions: [
            execution,
            { ...execution, key: 'failed', attempts: [attempt, { ...attempt, retry: 1 }] },
            outside,
          ],
        },
      ],
    },
  ]
  detail.snapshot.missing = [secret, 'failed'].map((key) => ({
    key,
    producerId: source.producerId,
  }))
  const result = summary()
  assert.deepEqual(
    [result.actual, result.missing, result.extra, result.ambiguous, result.unaccepted],
    [3, 1, 1, 1, 2],
  )
  assert.equal(impact(detail, { status: 'unknown' }, ref).items?.[0].accepted, false)
  assert.ok(!JSON.stringify(impact(detail, {}, ref)).includes(secret))
  execution.attempts.push(attempt)
  assert.equal(summary().missing, 0)
  assert.equal(summary().ambiguous, 1)
  outside.attempts.push(attempt)
  assert.equal(summary().ambiguous, 2)
  assert.equal(summary().extra, 2)
})

test('分片数增加时全局摘要保持紧凑，仅指定执行器时附加对应计数', () => {
  const detail = fixture()
  const source = detail.plan.producers[0]
  for (let i = 0; i < 100; i++)
    detail.plan.producers.push({ ...source, producerId: String(i), runner: 'sql' })
  const global = impact(detail, { file }, ref).summary
  assert.equal(global.current, 101)
  assert.equal(global.adopted, 202)
  assert.equal(global.actual, null)
  assert.ok(global.file)
  assert.equal(global.runnerSelection, undefined)
  assert.ok(JSON.stringify(global).length < 700)
  const selected = impact(detail, { runner: 'exunit' }, ref)
  assert.equal(selected.summary.adopted, 202)
  assert.equal((selected.summary.runnerSelection as { adopted: number }).adopted, 2)
  assert.ok(selected.items?.length)
})
