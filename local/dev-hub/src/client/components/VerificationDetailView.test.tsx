import assert from 'node:assert/strict'
import test from 'node:test'

import type { VerificationDetail, VerificationProducer } from '@shared/verification'
import { renderToStaticMarkup } from 'react-dom/server'

import { VerificationDetailView } from './VerificationDetailView'

function fixture(): VerificationDetail {
  const counts = { planned: 3, completed: 1, accepted: 0 }
  const producerId = 'sql-1'
  const producer: VerificationProducer = {
    producerId,
    required: true,
    side: 'candidate',
    shard: 1,
    counts,
    verdict: 'failed',
    cleanup: 'none',
    cleanupRequired: true,
    executions: [
      {
        key: 'one',
        extra: false,
        accepted: false,
        completed: true,
        attempts: [
          { status: 'failed', retry: 0, durationMs: 3, steps: [], sampleValid: false },
          { status: 'passed', retry: 1, durationMs: 4, steps: ['read'], sampleValid: true },
        ],
      },
      {
        key: 'two',
        extra: false,
        accepted: false,
        completed: false,
        attempts: [{ status: 'failed', retry: 0, durationMs: 5, steps: [], sampleValid: false }],
      },
      {
        key: 'extra',
        extra: true,
        accepted: true,
        completed: true,
        attempts: [{ status: 'passed', retry: 0, durationMs: 7, steps: [], sampleValid: true }],
      },
    ],
    targets: [
      { key: 'one', id: 'post.read', passed: false, missingSteps: [] },
      { key: 'one', id: 'post.edit', passed: false, missingSteps: ['write'] },
    ],
  }
  const failure = { producerId, code: 'execution', status: 'failed', key: 'two' }
  const row = {
    id: 'run',
    attempt: 1,
    startedAt: 1000,
    initiator: 'CLI',
    state: 'running',
    verdict: 'failed',
    freshness: 'current',
    scope: 'targeted',
    source: 'local',
    candidateCommit: 'candidate',
    verified: false,
    wallMs: null,
    firstFeedbackMs: null,
  }
  return {
    row,
    plan: {
      files: [],
      mode: 'workspace',
      changes: 1,
      policy: {},
      tools: {},
      environment: {},
      sampling: {},
      producers: [
        {
          producerId,
          runner: 'sql',
          native: { workflow: 'local', run: 'run', job: 'sql', attempt: 1 },
          items: ['one', 'two', 'three'].map((key) => ({
            key,
            targets: [],
            sampleRequired: false,
          })),
        },
      ],
    },
    snapshot: {
      ...row,
      version: 1,
      bind: {
        workspaceId: 'local',
        verificationId: 'run',
        attempt: 1,
        baseCommit: 'base',
        candidateCommit: 'candidate',
        workspaceDigest: 'workspace',
        planDigest: 'plan',
      },
      counts,
      runners: [{ runner: 'sql', counts, verdict: 'failed', producers: [producer] }],
      failures: [failure],
      reasons: [
        failure,
        { producerId, code: 'blocked', reason: 'resource-conflict', status: 'incomplete' },
      ],
      warnings: [],
      missing: [],
      extra: [],
      cleanupPending: true,
      comparable: false,
      drift: false,
      monitoringGap: false,
      generatedAt: 3000,
      notApplicable: [{ runner: 'system', reason: 'not-requested' }],
      activity: {
        state: 'running',
        watermarks: {},
        progress: [
          { producerId, sequence: 3, phase: 'progress', at: 2500, completed: 1, planned: 3 },
        ],
        gaps: [],
        conflicts: [],
        timedOut: [],
        firstFailure: { producerId, at: 2000, errorRef: 'failure-first' },
      },
    },
  }
}

test('首败置顶，保留活动进度，终局只计一次且排除计划外执行', () => {
  const html = renderToStaticMarkup(<VerificationDetailView detail={fixture()} />)
  assert.ok(
    html.indexOf('failure-first') >= 0 && html.indexOf('failure-first') < html.indexOf('业务验收'),
  )
  for (const text of [
    '完成 2 / 3',
    '通过 1 / 2',
    '核销 0 / 3',
    '事件进度 1 / 3',
    '重试 1',
    'post.read · post.edit',
    '缺少 write',
    '资源冲突',
    '必要清理未完成',
    'System · 未请求',
    '已用 2.00 s',
  ])
    assert.ok(html.includes(text), text)
})

test('重复身份和缺失证据显示未知，缺少时序时保留所有失败', () => {
  const detail = fixture()
  const { snapshot } = detail
  delete snapshot.activity.firstFailure
  snapshot.failures.push({ code: 'budget', status: 'failed', producerId: 'sql-1' })
  snapshot.reasons.push({
    code: 'ambiguous-key',
    status: 'unknown',
    producerId: 'sql-1',
    key: 'one',
  })
  detail.plan.producers[0].items.push(detail.plan.producers[0].items[0])
  const html = renderToStaticMarkup(<VerificationDetailView detail={detail} />)
  assert.match(html, /先后顺序未知/)
  assert.match(html, /身份不明/)
  assert.match(html, /耗时未知/)
  assert.doesNotMatch(html, /首个可信失败/)
})

test('现行与候选展开、采用计划和原生差异按实例展示', () => {
  const detail = fixture()
  const source = detail.plan.producers[0]
  const discovered = ['one', 'two', 'three']
  source.selection = {
    discovered,
    invocation: 'selected',
    current: { selected: ['one', 'two', 'three'], expected: discovered, unknown: [] },
    candidate: { selected: ['one'], expected: ['one'], unknown: [] },
    adopted: discovered,
    added: [],
    removed: ['two', 'three'],
    retained: ['one'],
  }
  const html = renderToStaticMarkup(<VerificationDetailView detail={detail} />)
  assert.match(html, /候选展开 · 1/)
  assert.match(html, /实际执行 · 3/)
  assert.match(html, /实际缺项 · 1/)
  assert.match(html, /额外执行 · 1/)
  detail.snapshot.reasons.push({
    producerId: source.producerId,
    code: 'missing-report',
    status: 'incomplete',
  })
  assert.match(renderToStaticMarkup(<VerificationDetailView detail={detail} />), /实际执行 · 未知/)
})
