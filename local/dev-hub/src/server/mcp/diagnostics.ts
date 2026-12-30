import { createHash } from 'node:crypto'

import type { THubSnapshot } from '../../shared/contracts.ts'
import { assertionValues, type VerificationDetail } from '../../shared/verification.ts'
import { SERVICE_DEFINITIONS } from '../services.ts'
import type { Projection, Query, Ref } from './types.ts'
import { planEntries } from './verification.ts'

type Failure = VerificationDetail['snapshot']['failures'][number]
type Event = NonNullable<VerificationDetail['snapshot']['activity']['firstFailure']>

const runners = new Set(['compile', 'exunit', 'sql', 'vitest', 'system', 'e2e'])
const codes = new Set(['execution', 'runner-exit', 'budget', 'empty-selection', 'system-gap'])
const registered = new Set(SERVICE_DEFINITIONS.map(({ id }) => id))

function natural(value: unknown) {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0 ? value : null
}

function check(detail: VerificationDetail, producerId?: string) {
  const runner = detail.plan.producers.find((p) => p.producerId === producerId)?.runner
  return runner && runners.has(runner) ? runner : 'unknown'
}

function category(issue: Failure) {
  return codes.has(issue.code) ? issue.code : 'unknown'
}

function matches(event: Event, issue: Failure) {
  if (issue.producerId !== event.producerId) return false
  if (issue.errorRef === event.errorRef) return true
  if (issue.code !== 'execution' || typeof issue.key !== 'string') return false
  // 进度事件以原生测试键的 JSON 摘要标识失败。
  const digest = createHash('sha256').update(JSON.stringify(issue.key)).digest('hex')
  const id = 'failure-' + digest
  return (
    event.errorRef === id ||
    (event.errorRef.startsWith(id + '-') && !!assertionValues(event.errorRef))
  )
}

function eventId(event: Event, ref: Ref) {
  return ref('error', JSON.stringify(['event', event.producerId, event.errorRef, event.at]))
}

function groupId(runner: string, code: string, ref: Ref) {
  return ref('error', JSON.stringify(['group', runner, code]))
}

function location(detail: VerificationDetail, issue: Failure | undefined, ref: Ref, event?: Event) {
  if (!issue?.key && !event) return {}
  for (const entry of planEntries(detail, ref)) {
    const producerId = entry.producer.producerId
    const key = entry.item.key
    if (issue?.key) {
      if (producerId !== issue.producerId || key !== issue.key) continue
    } else if (!event || !matches(event, { producerId, key, code: 'execution', status: 'failed' }))
      continue
    return { entryId: entry.entryId, case: entry.businesses[0] }
  }
  return {}
}

/** 优先采用连续事件中的首败，缺少时序时定位唯一可确定的失败用例。 */
export function firstFailure(detail: VerificationDetail, ref: Ref): Record<string, unknown> | null {
  const { activity, failures } = detail.snapshot
  const event = activity.firstFailure
  if (event) {
    const issue = failures.find((row) => matches(event, row))
    return {
      id: eventId(event, ref),
      ...(detail.plan.policy?.graph && { errorRef: event.errorRef }),
      check: check(detail, event.producerId),
      at: natural(event.at),
      ...location(detail, issue, ref, event),
    }
  }
  const cases = failures.filter((issue) => issue.code !== 'runner-exit')
  const issue = failures.length === 1 ? failures[0] : cases.length === 1 ? cases[0] : undefined
  if (!issue) return null
  const runner = check(detail, issue.producerId)
  const code = category(issue)
  return {
    id: groupId(runner, code, ref),
    check: runner,
    code,
    at: null,
    ...location(detail, issue, ref),
  }
}

function context(issue: Failure, ref: Ref, entries: Map<string, string>) {
  const code = category(issue)
  const evidence = ref(
    'error',
    JSON.stringify(['evidence', issue.producerId, issue.key, issue.errorRef, issue.retry, code]),
  )
  const retry = natural(issue.retry)
  if (code === 'runner-exit') return { evidence, expected: 0, actual: natural(issue.exitCode) }
  const entryId = entries.get(JSON.stringify([issue.producerId, issue.key]))
  if (code === 'execution')
    return {
      evidence,
      entryId,
      expected: 'passed',
      actual: 'failed',
      retry,
      ...assertionValues(issue.errorRef),
    }
  return { evidence, code }
}

/** 按执行器与失败类别汇总终局证据，按引用展开有限字段。 */
export function diagnostics(detail: VerificationDetail, q: Query, ref: Ref): Projection {
  const { failures, activity } = detail.snapshot
  const event = activity.firstFailure
  const first = firstFailure(detail, ref)
  const groups = new Map<
    string,
    { check: string; code: string; issues: Failure[]; latestAt: number | null }
  >()
  let observed = false
  for (const issue of failures) {
    const runner = check(detail, issue.producerId)
    const code = category(issue)
    const id = groupId(runner, code, ref)
    const group = groups.get(id) ?? { check: runner, code, issues: [], latestAt: null }
    group.issues.push(issue)
    if (event && matches(event, issue)) {
      observed = true
      if (group.issues.length === 1) group.latestAt = natural(event.at)
    }
    if (group.issues.length > 1) group.latestAt = null
    groups.set(id, group)
  }
  const summary = { failures: failures.length, firstFailure: first }
  if (q.errorId) {
    const entries = new Map<string, string>()
    for (const entry of planEntries(detail, ref)) {
      entries.set(JSON.stringify([entry.producer.producerId, entry.item.key]), entry.entryId)
    }
    if (event && first?.id === q.errorId) {
      const matching = failures.filter((issue) => matches(event, issue))
      return {
        summary: { ...first, confirmed: matching.length > 0 },
        items: matching.map((issue) => context(issue, ref, entries)),
      }
    }
    const group = groups.get(q.errorId)
    if (!group) return { summary: {}, error: 'unauthorized' }
    return {
      summary: { id: q.errorId, check: group.check, code: group.code, count: group.issues.length },
      items: group.issues.map((issue) => context(issue, ref, entries)),
    }
  }
  const items: Record<string, unknown>[] = Array.from(groups, ([id, group]) => ({
    id,
    check: group.check,
    code: group.code,
    count: group.issues.length,
    latestAt: group.latestAt,
  }))
  if (event && !observed)
    items.unshift({ ...first, code: 'observed', count: 1, latestAt: natural(event.at) })
  return { summary, items }
}

/** 只读取已登记服务的当前异常，快照缺少历史次数时明确返回未知。 */
export function serviceDiagnostics(services: unknown, q: Query, ref: Ref): Projection {
  if (!q.serviceId || !registered.has(q.serviceId)) return { summary: {}, error: 'unauthorized' }
  const rows = (services as THubSnapshot | null)?.services
  const matches = Array.isArray(rows) ? rows.filter((row) => row?.id === q.serviceId) : []
  if (matches.length !== 1) return { summary: {}, error: 'no_data' }
  const service = matches[0]
  const { status } = service
  if (status !== 'error' && status !== 'unavailable') {
    if (q.errorId) return { summary: {}, error: 'unauthorized' }
    return { summary: { serviceId: q.serviceId, count: 0 }, items: [] }
  }
  const latestAt = natural(service.endedAt)
  const id = ref(
    'error',
    JSON.stringify(['service', q.serviceId, status, natural(service.startedAt), latestAt]),
  )
  const summary = { serviceId: q.serviceId, id, code: status, count: null, latestAt }
  if (!q.errorId) return { summary: { serviceId: q.serviceId }, items: [summary] }
  if (id !== q.errorId) return { summary: {}, error: 'unauthorized' }
  return {
    summary,
    items: [{ expected: 'running', actual: status, exitCode: natural(service.exitCode) }],
  }
}
