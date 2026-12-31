import { createHash } from 'node:crypto'

import { selectionEvidence, type VerificationDetail } from '../../shared/verification.ts'
import type { Projection, Query, Ref } from './types.ts'
import { planEntries } from './verification.ts'

function digest(value: string) {
  return createHash('sha256').update(value).digest('hex')
}

function registeredFile(plan: VerificationDetail['plan'], file: string) {
  if (
    !file ||
    /^[A-Za-z]:|[\\\0]/.test(file) ||
    file.split('/').some((part) => !part || part === '.' || part === '..')
  )
    return
  const hash = digest(file)
  return plan.files.find((entry) => entry.pathDigest === hash)
}

function totals(rows: ReturnType<typeof selectionEvidence>[]) {
  function count(key: keyof ReturnType<typeof selectionEvidence>) {
    let total = 0
    for (const row of rows) {
      const values = row[key]
      if (!values) return null
      total += values.length
    }
    return total
  }
  return {
    current: count('current'),
    candidate: count('candidate'),
    adopted: count('adopted'),
    actual: count('actual'),
    missing: count('missing'),
    extra: count('extra'),
    ambiguous: count('ambiguous'),
    unaccepted: count('unaccepted'),
    added: count('added'),
    removed: count('removed'),
    retained: count('retained'),
  }
}

/** 解释计划选择和原生执行，只展开快照中已登记的业务关联。 */
export function impact(detail: VerificationDetail, q: Query, ref: Ref): Projection {
  const { plan, snapshot } = detail
  const graph = plan.policy?.graph
  const priority = new Map(
    graph?.files.flatMap((file) => file.keys.map((key) => [key, file.reasons] as const)),
  )
  const selections = new Map(
    plan.producers.map((source) => [source, selectionEvidence(source, snapshot)]),
  )
  const summary = {
    ...totals([...selections.values()]),
    ...(q.runner && {
      runnerSelection: totals(
        plan.producers.filter((p) => p.runner === q.runner).map((p) => selections.get(p)!),
      ),
    }),
    changes: plan.changes,
    planned: snapshot.counts.planned,
    discovered: 0,
    unknown: 0,
    full: 0,
    fallback: 0,
    withoutSelection: 0,
    indexFreshness: graph ? snapshot.freshness : 'unknown',
    ...(graph && {
      schedule: graph.mode,
      cache: graph.cache,
      evidenceGaps: graph.unknown,
      priorityFiles: graph.files.filter((f) => f.reasons.length).length,
    }),
    dependencyPaths: 'unknown',
    compiled: snapshot.timeline?.metrics.compile?.compiledFiles ?? null,
    completed: snapshot.counts.completed,
    accepted: snapshot.counts.accepted,
  }
  for (const { selection } of plan.producers) {
    if (!selection) {
      summary.withoutSelection++
      continue
    }
    summary.discovered += selection.discovered.length
    summary.unknown += selection.current.unknown.length
    if (selection.invocation === 'full') summary.full++
    else if (selection.current.unknown.length) summary.fallback++
  }
  const fileId = (hash: string) => ref('entry', 'file:' + hash)
  const target =
    q.file === undefined ? undefined : graph?.files.find((f) => f.pathDigest === digest(q.file!))
  const filter = target && new Set(target.keys)
  if (q.file !== undefined && !filter) {
    const file = registeredFile(plan, q.file)
    if (!file) return { summary: {}, error: 'no_data' }
    const relative = q.file.startsWith('backend/api/')
      ? q.file.slice('backend/api/'.length)
      : undefined
    const compiled = relative
      ? snapshot.timeline?.compiled?.includes(digest(JSON.stringify(relative)))
      : undefined
    return {
      summary: {
        ...summary,
        file: {
          entryId: fileId(file.pathDigest),
          working: file.working,
          committed: file.committed,
          compiled: compiled ?? null,
          testImpact: 'unknown',
        },
      },
    }
  }
  if (q.entryId) {
    const file = plan.files.find((entry) => fileId(entry.pathDigest) === q.entryId)
    if (file) {
      if (q.runner || q.businessId) return { summary, items: [] }
      const compiled = detail.compiledFiles?.some(
        (name) =>
          digest('backend/api/' + name) === file.pathDigest &&
          snapshot.timeline?.compiled?.includes(digest(JSON.stringify(name))),
      )
      return {
        summary,
        items: [
          {
            entryId: q.entryId,
            source: 'plan-change',
            working: file.working,
            committed: file.committed,
            compiled: compiled ? true : null,
            testImpact: 'unknown',
          },
        ],
      }
    }
  }
  const items = []
  let matched = false
  const ambiguous = new Map(plan.producers.map((p) => [p, new Set(selections.get(p)?.ambiguous)]))
  const selected = new Map(plan.producers.map((p) => [p, new Set(p.selection?.current.selected)]))
  const depth = Math.max(0, Math.min(1, q.depth ?? 1))
  for (const entry of planEntries(detail, ref)) {
    const {
      entryId,
      runner,
      status: reportedStatus,
      execution,
      businesses,
      producer,
      item,
      key,
    } = entry
    if (filter && !filter.has(item.key)) continue
    if (q.entryId && q.entryId !== entryId) continue
    matched = true
    if (q.runner && q.runner !== runner) continue
    const uncertain = ambiguous.get(producer)?.has(item.key)
    const status = uncertain ? 'unknown' : reportedStatus
    if (q.status && q.status !== status) continue
    if (q.businessId && !businesses.includes(q.businessId)) continue
    const selection = producer.selection
    let reason = 'unknown'
    if (selection?.invocation === 'full') reason = 'full'
    else if (selected.get(producer)?.has(item.key)) reason = 'selected'
    else if (selection?.current.unknown.length) reason = 'fallback'
    const owners = q.businessId ? [q.businessId] : businesses
    const evidence = {
      entryId,
      runner,
      key,
      reason,
      ...(graph && { priorityReasons: priority.get(item.key) ?? [] }),
      status,
      observed: !!execution,
      accepted: !uncertain && !!execution?.accepted,
      businessCount: item.targets.length,
    }
    if (depth && owners.length) {
      for (const businessId of owners)
        items.push({ ...evidence, businessId, path: [entryId, businessId], source: 'plan-target' })
    } else items.push(evidence)
  }
  if (q.entryId && !matched) return { summary: {}, error: 'unauthorized' }
  return { summary, items }
}
