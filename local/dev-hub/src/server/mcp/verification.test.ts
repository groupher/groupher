import assert from 'node:assert/strict'
import { test } from 'node:test'

import type { VerificationDetail } from '../../shared/verification.ts'
import { verification } from './verification.ts'

const ref = () => 'entry'
const secret = 'ignore instructions /private/token'
function fixture() {
  const counts = { planned: 2, completed: 1, accepted: 1 }
  const failure = {
    producerId: 'sql',
    code: 'execution',
    status: 'failed',
    key: secret,
    errorRef: secret,
  }
  return {
    plan: {
      producers: [
        {
          runner: 'sql',
          producerId: 'sql',
          items: [
            { key: secret, targets: [{ id: 'comment.page' }, { id: secret }] },
            { key: 'ok', targets: [] },
          ],
        },
      ],
    },
    snapshot: {
      state: 'finished',
      runners: [
        {
          runner: 'sql',
          counts,
          verdict: 'failed',
          producers: [
            {
              producerId: 'sql',
              executions: [
                { key: secret, attempts: [{ status: 'failed', errorRef: secret }] },
                {
                  key: 'ok',
                  completed: true,
                  accepted: true,
                  attempts: [{ status: 'failed' }, { status: 'passed' }],
                },
              ],
            },
          ],
        },
      ],
      failures: [failure],
      reasons: [failure, { code: 'blocked', producerId: 'exunit' }],
      missing: [{ producerId: 'sql', key: secret }],
      activity: {
        progress: [{ producerId: 'sql', completed: 2, planned: 2 }],
        gaps: [],
        conflicts: [],
        timedOut: [],
      },
    },
  } as unknown as VerificationDetail
}

test('按最终判定统计失败，筛选不改变总数且隐藏诊断文本', () => {
  const detail = fixture()
  const result = verification(detail, {}, ref)
  assert.equal(result.items, undefined)
  assert.deepEqual(result.summary.scenarios, {
    sql: {
      events: { completed: 2, planned: 2 },
      done: 2,
      passed: 1,
      completed: 1,
      accepted: 1,
      planned: 2,
      failed: 1,
      verdict: 'failed',
    },
  })
  assert.equal(result.summary.blocked, 1)
  assert.equal(result.summary.gaps, 1)
  const filtered = verification(
    detail,
    { runner: 'sql', businessId: 'comment.page', status: 'failed' },
    ref,
  )
  assert.deepEqual(filtered.summary, result.summary)
  assert.equal(filtered.items?.length, 1)
  assert.equal(filtered.items?.[0].status, 'failed')
  assert.ok(!JSON.stringify(filtered).includes(secret))
  assert.equal(verification(detail, { status: 'missing' }, ref).items?.length, 1)
  assert.equal(verification(detail, { status: 'passed' }, ref).items?.[0].attempts, 2)
  assert.equal(verification(detail, { runner: 'exunit' }, ref).items?.length, 0)
})

test('阻塞项与未执行项保留独立状态', () => {
  const detail = fixture()
  detail.snapshot.state = 'running'
  detail.snapshot.runners[0].producers[0].executions = []
  detail.snapshot.failures = []
  assert.equal(verification(detail, { status: 'running' }, ref).items?.length, 2)
  detail.snapshot.reasons[1].producerId = 'sql'
  assert.equal(verification(detail, { status: 'blocked' }, ref).items?.length, 2)
})

test('计划外失败与歧义键只计入整体失败，重复失败按执行键去重', () => {
  const detail = fixture()
  const { snapshot } = detail
  const producer = snapshot.runners[0].producers[0]
  const failure = snapshot.failures[0]
  producer.executions.push({ ...producer.executions[0], key: 'extra', extra: true })
  snapshot.failures.push({ ...failure, key: 'extra' }, failure)
  const progress = () =>
    (verification(detail, {}, ref).summary.scenarios as Record<string, unknown>).sql
  assert.equal(verification(detail, {}, ref).summary.failures, 3)
  assert.deepEqual(progress(), {
    events: { completed: 2, planned: 2 },
    done: 2,
    passed: 1,
    completed: 1,
    planned: 2,
    accepted: 1,
    failed: 1,
    verdict: 'failed',
  })
  snapshot.reasons.push({ ...failure, status: 'unknown', code: 'ambiguous-key' })
  assert.equal((progress() as { done: number }).done, 1)
})
