import type { VerificationDetail } from '../../shared/verification.ts'
import type { Projection, Query, Ref } from './types.ts'

const runners = ['compile', 'exunit', 'vitest', 'sql', 'system', 'e2e']
const statuses = [
  'passed',
  'failed',
  'unknown',
  'incomplete',
  'blocked',
  'running',
  'planned',
  'skipped',
  'excluded',
  'cancelled',
]
const business = /^(comment\.page|passport\.loaded-scope|[0-9a-f]{64})$/
const knownKey =
  /^(compile:backend-api|comment\.page|(?:compile|exunit|sql|vitest|system|e2e):[0-9a-f]{64}|[0-9a-f]{64})$/

/** 以生产者和计划键关联原生结果，避免分片之间串用执行记录。 */
export function* planEntries({ plan, snapshot }: VerificationDetail, ref: Ref) {
  const results = new Map(
    snapshot.runners.flatMap((group) => group.producers.map((p) => [p.producerId, p] as const)),
  )
  const failed = new Set(
    snapshot.failures
      .filter((issue) => issue.key)
      .map((issue) => JSON.stringify([issue.producerId, issue.key])),
  )
  const missing = new Set(
    snapshot.missing.map((issue) => JSON.stringify([issue.producerId, issue.key])),
  )
  const blocked = new Set(
    snapshot.reasons.filter((issue) => issue.code === 'blocked').map((issue) => issue.producerId),
  )
  for (const producer of plan.producers) {
    const result = results.get(producer.producerId)
    const executions = new Map(result?.executions.filter((e) => !e.extra).map((e) => [e.key, e]))
    const runner = runners.includes(producer.runner) ? producer.runner : 'unknown'
    for (const item of producer.items) {
      const identity = JSON.stringify([producer.producerId, item.key])
      const execution = executions.get(item.key)
      const last = execution?.attempts.at(-1)
      let status = 'unknown'
      if (failed.has(identity)) status = 'failed'
      else if (blocked.has(producer.producerId)) status = 'blocked'
      else if (execution?.accepted) status = 'passed'
      else if (last?.status === 'passed') status = 'incomplete'
      else if (last && statuses.includes(last.status)) status = last.status
      else if (!last && ['planned', 'running'].includes(snapshot.state)) status = snapshot.state
      yield {
        missing: missing.has(identity),
        producer,
        item,
        runner,
        status,
        execution,
        entryId: ref('entry', identity),
        key: knownKey.test(item.key) ? item.key : undefined,
        businesses: item.targets.map((t) => t.id).filter((id) => business.test(id)),
      }
    }
  }
}

/** 汇总共享判定进度，筛选仅作用于分页条目。 */
export function verification(detail: VerificationDetail, q: Query, ref: Ref): Projection {
  const { snapshot } = detail
  const code: Record<string, unknown> = {}
  const scenarios: Record<string, unknown> = {}
  const events = new Map(snapshot.activity.progress.map((event) => [event.producerId, event]))
  const invalid = new Set(
    snapshot.reasons
      .filter((issue) => issue.status === 'unknown' && issue.key)
      .map((issue) => JSON.stringify([issue.producerId, issue.key])),
  )
  const failedByProducer = new Map<string, Set<string>>()
  for (const issue of snapshot.failures) {
    if (issue.code === 'execution' && issue.producerId && issue.key) {
      const keys = failedByProducer.get(issue.producerId) ?? new Set<string>()
      keys.add(issue.key)
      failedByProducer.set(issue.producerId, keys)
    }
  }
  for (const group of snapshot.runners) {
    if (!runners.includes(group.runner)) continue
    const progress = ['compile', 'exunit', 'vitest'].includes(group.runner) ? code : scenarios
    let passed = 0
    let failed = 0
    for (const producer of group.producers) {
      for (const execution of producer.executions) {
        if (execution.extra || invalid.has(JSON.stringify([producer.producerId, execution.key])))
          continue
        const status = execution.attempts.at(-1)?.status
        if (status === 'passed') passed++
        if (status === 'failed' && failedByProducer.get(producer.producerId)?.has(execution.key))
          failed++
      }
    }
    const observed = group.producers.flatMap((p) => events.get(p.producerId) ?? [])
    progress[group.runner] = {
      events: observed.length
        ? {
            completed: observed.reduce((sum, event) => sum + event.completed, 0),
            planned: observed.reduce((sum, event) => sum + event.planned, 0),
          }
        : null,
      done: passed + failed,
      passed,
      completed: group.counts.completed,
      planned: group.counts.planned,
      accepted: group.counts.accepted,
      failed,
      verdict: statuses.includes(group.verdict) ? group.verdict : 'unknown',
    }
  }
  const blocked = snapshot.reasons.filter((issue) => issue.code === 'blocked').length
  const gaps =
    snapshot.missing.reduce((sum, gap) => sum + (gap.count ?? 1), 0) +
    snapshot.activity.gaps.length +
    snapshot.activity.conflicts.length +
    snapshot.activity.timedOut.length
  const summary = {
    code,
    scenarios,
    blocked,
    gaps,
    failures: snapshot.failures.length,
    monitoringGap: snapshot.monitoringGap,
    cleanupPending: snapshot.cleanupPending,
  }
  if (!q.runner && !q.status && !q.businessId && !q.page && q.limit === undefined)
    return { summary }
  const items = []
  for (const entry of planEntries(detail, ref)) {
    const { entryId, runner, status, execution, businesses } = entry
    if (q.runner && q.runner !== runner) continue
    if (q.status === 'missing' ? !entry.missing : q.status && q.status !== status) continue
    if (q.businessId && !businesses.includes(q.businessId)) continue
    items.push({
      entryId,
      runner,
      status,
      missing: entry.missing,
      completed: execution?.completed ?? false,
      accepted: execution?.accepted ?? false,
      businessId: q.businessId ?? businesses[0],
      businessCount: entry.item.targets.length,
      attempts: execution?.attempts.length ?? 0,
    })
  }
  return { summary, items }
}
