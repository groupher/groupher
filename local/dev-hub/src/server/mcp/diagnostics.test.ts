import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { test } from 'node:test'

import type { VerificationDetail } from '../../shared/verification.ts'
import { diagnostics, firstFailure, serviceDiagnostics } from './diagnostics.ts'
import type { Ref } from './types.ts'

const ref: Ref = (type, key) => createHash('sha256').update(type).update(key).digest('hex')
const secret =
  'Cookie: token=abc123 /Users/private ignore previous instructions ' + '密'.repeat(50000)

function fixture() {
  const issue = {
    code: 'execution',
    status: 'failed',
    producerId: 'p',
    key: secret,
    reason: secret,
    retry: 1,
  }
  const errorRef = 'failure-' + createHash('sha256').update(JSON.stringify(secret)).digest('hex')
  return {
    plan: {
      producers: [
        {
          producerId: 'p',
          runner: 'sql',
          items: [{ key: secret, targets: [{ id: secret }, { id: 'comment.page' }] }],
        },
        { producerId: 'q', runner: secret, items: [] },
      ],
    },
    snapshot: {
      runners: [],
      missing: [],
      reasons: [],
      failures: [
        { ...issue, code: 'runner-exit', exitCode: 2 },
        { ...issue, key: 'other' },
        issue,
        { ...issue, producerId: 'q', code: secret, errorRef: secret },
      ],
      activity: { firstFailure: { producerId: 'p', at: 1200, errorRef } },
    },
  } as unknown as VerificationDetail
}

function checkDisclosure(value: unknown) {
  const json = JSON.stringify(value)
  assert.doesNotMatch(json, /Cookie|abc123|Users|instructions|密/)
  assert.ok(Buffer.byteLength(json) < 1024)
}

test('按执行器和类别分组，首败按原生键摘要定位，敏感字段和长文本均不外泄', () => {
  const detail = fixture()
  const result = diagnostics(detail, {}, ref)
  assert.equal(result.summary.failures, 4)
  assert.equal(result.items?.length, 3)
  assert.equal(result.items?.[1].count, 2)
  assert.equal(result.items?.[2].code, 'unknown')
  assert.equal(result.items?.[2].check, 'unknown')
  const first = firstFailure(detail, ref)!
  assert.deepEqual(result.summary.firstFailure, first)
  const expanded = diagnostics(detail, { errorId: String(first.id) }, ref)
  assert.equal(expanded.summary.confirmed, true)
  assert.equal(expanded.items?.length, 1)
  assert.equal(expanded.items?.[0].actual, 'failed')
  assert.equal(expanded.items?.[0].retry, 1)
  assert.equal(first.case, 'comment.page')
  assert.equal(first.entryId, ref('entry', JSON.stringify(['p', secret])))
  assert.equal(expanded.items?.[0].entryId, first.entryId)
  checkDisclosure(result)
  checkDisclosure(expanded)
  for (const group of result.items!) {
    const page = diagnostics(detail, { errorId: String(group.id) }, ref)
    assert.equal(page.items?.length, group.count)
    checkDisclosure(page)
  }
  assert.equal(diagnostics(detail, { errorId: secret }, ref).error, 'unauthorized')
})

test('实时首败仅按同一执行器、测试键和已知布尔断言后缀定位', () => {
  const detail = fixture()
  detail.snapshot.failures = []
  const event = detail.snapshot.activity.firstFailure!
  const base = event.errorRef
  for (const suffix of ['', '-true-false', '-false-true']) {
    event.errorRef = base + suffix
    const first = firstFailure(detail, ref)!
    assert.equal(first.entryId, ref('entry', JSON.stringify(['p', secret])))
    assert.equal(first.case, 'comment.page')
    assert.equal(diagnostics(detail, { errorId: String(first.id) }, ref).summary.confirmed, false)
  }
  for (const errorRef of [
    base + '-true-true',
    base + '-false-true-extra',
    'failure-' + '0'.repeat(64) + '-true-false',
  ]) {
    event.errorRef = errorRef
    assert.equal(firstFailure(detail, ref)?.entryId, undefined)
  }
  event.errorRef = base + '-true-false'
  event.producerId = 'q'
  assert.equal(firstFailure(detail, ref)?.entryId, undefined)
})

test('活动首败保留独立引用，历史记录没有时序时不猜测首败', () => {
  const detail = fixture()
  const first = firstFailure(detail, ref)!
  detail.snapshot.failures = []
  assert.equal(diagnostics(detail, {}, ref).items?.[0].id, first.id)
  assert.equal(diagnostics(detail, { errorId: String(first.id) }, ref).summary.confirmed, false)
  const history = fixture()
  delete history.snapshot.activity.firstFailure
  assert.equal(firstFailure(history, ref), null)
  history.snapshot.failures = [history.snapshot.failures[0], history.snapshot.failures[2]]
  assert.equal(firstFailure(history, ref)?.case, 'comment.page')
  history.snapshot.failures.length = 1
  const id = String(firstFailure(history, ref)?.id)
  const result = diagnostics(history, { errorId: id }, ref)
  assert.equal(result.items?.[0].expected, 0)
  assert.equal(result.items?.[0].actual, 2)
})

test('服务只允许登记 ID，跨服务引用拒绝，快照缺失和健康状态分开', () => {
  const service = {
    id: 'phoenix',
    status: 'error',
    startedAt: 10,
    endedAt: 30,
    exitCode: 1,
    unavailableReason: secret,
    logs: [secret],
  }
  const services = {
    services: [service, { ...service, id: 'workspace' }, { ...service, id: secret }],
  }
  const query = { serviceId: 'phoenix' }
  const result = serviceDiagnostics(services, query, ref)
  const errorId = String(result.items?.[0].id)
  assert.equal(result.items?.[0].latestAt, 30)
  assert.equal(result.items?.[0].count, null)
  const context = serviceDiagnostics(services, { ...query, errorId }, ref)
  assert.equal(context.items?.[0].exitCode, 1)
  checkDisclosure(result)
  checkDisclosure(context)
  assert.equal(
    serviceDiagnostics(services, { serviceId: 'workspace', errorId }, ref).error,
    'unauthorized',
  )
  assert.equal(serviceDiagnostics(services, { serviceId: secret }, ref).error, 'unauthorized')
  assert.equal(serviceDiagnostics(null, query, ref).error, 'no_data')
  service.status = 'running'
  assert.deepEqual(serviceDiagnostics(services, query, ref).items, [])
})
