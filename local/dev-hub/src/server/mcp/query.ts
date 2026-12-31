import { setTimeout as delay } from 'node:timers/promises'

import type {
  VerificationDetail,
  VerificationIndex,
  VerificationRow,
} from '../../shared/verification.ts'
import type { HubRead } from './binding.ts'
import { validate } from './contract.ts'
import { firstFailure, diagnostics, serviceDiagnostics } from './diagnostics.ts'
import { impact } from './impact.ts'
import { Pages, hash } from './pages.ts'
import { status } from './status.ts'
import type { Projection, Query } from './types.ts'
import { verification } from './verification.ts'

type Source = {
  workspace: string
  workspaceId: string
  read: () => Promise<HubRead>
  estimate?: (detail: VerificationDetail, path?: string) => Promise<unknown>
  records: (id?: string, attempt?: number) => Promise<VerificationDetail | VerificationIndex | null>
}
const active = (row: VerificationRow) =>
  row.source === 'local' && ['running', 'planned'].includes(row.state)
const candidate = (row: VerificationRow) => ({
  verificationId: row.id,
  attempt: row.attempt,
  revision: row.candidateCommit.slice(0, 10),
  label: row.label,
  initiator: row.initiator,
  startedAt: row.startedAt,
  scope: row.scope,
  source: row.source,
  state: row.state,
  verdict: row.verdict,
  freshness: row.freshness,
})
function queryScope(name: string, q: Query, tree: string) {
  const { after: _after, page: _page, waitMs: _wait, ...filters } = q
  return hash([tree, name, Object.entries(filters).sort()])
}

/** 每次会话固定宿主和权限，查询只消费登记的服务与共享验证快照。 */
export function createQueries(source: Source, now = Date.now) {
  const pages = new Pages(now)
  async function call(
    name: string,
    input: unknown,
    signal?: AbortSignal,
  ): Promise<Record<string, unknown>> {
    const q = validate(name, input)
    if (!q) return { error: 'invalid_query' }
    const until = now() + (q.waitMs ?? 0)
    const diagnostic = name === 'devhub_diagnostics'
    let scope = queryScope(name, q, source.workspaceId)
    const workspace = source.workspace
    for (;;) {
      if (signal?.aborted) return { error: 'cancelled' }
      const hub = await source.read()
      if (hub.state !== 'live' && hub.state !== 'offline') return { error: hub.state }
      if (hub.state === 'offline' && !q.history)
        return { workspace, hub: 'offline', error: 'offline' }
      const envelope = { workspace, hub: hub.state }
      const service = name === 'devhub_status' || !!q.serviceId
      const token = q.page ?? q.after
      const prior = token ? pages.position(token, scope, q.page ? 'page' : 'after') : null
      if (token && !prior) return { error: 'unauthorized' }
      const render = (
        summary: Record<string, unknown>,
        projection: Projection,
        mark: string,
        watch = false,
      ) => {
        if (projection.error) return { ...envelope, error: projection.error }
        const reset = prior && (prior.expired || (!!q.page && mark !== prior.mark))
        return pages.render(
          {
            ...envelope,
            ...summary,
            ...(reset ? { reset: true } : {}),
            ...(q.after ? { changed: true } : {}),
          },
          projection,
          scope,
          mark,
          reset ? 0 : (prior?.offset ?? 0),
          q.limit ?? 10,
          watch,
          diagnostic,
        )
      }
      if (service && hub.state === 'live') {
        const ref = pages.refs(source.workspaceId)
        const projection = diagnostic
          ? serviceDiagnostics(hub.services, q, ref)
          : status(hub.services, q, ref)
        const summary: Record<string, unknown> = { observedAt: now() }
        if (!diagnostic && !q.serviceId) {
          const index = await source.records()
          if (!index || !('runs' in index) || index.workspaceId !== source.workspaceId)
            return { error: 'unauthorized' }
          const runs = index.runs.filter(active)
          summary.activeCount = runs.length
          summary.active = runs.slice(0, 2).map(candidate)
          summary.moreActive = runs.length > 2
          summary.unavailable = index.unavailable
        }
        return render(summary, projection, hash([projection, summary.active]))
      }
      let id = q.verificationId,
        attempt = q.attempt
      if (!id) {
        const index = await source.records()
        if (!index || !('runs' in index) || index.workspaceId !== source.workspaceId)
          return { error: 'unauthorized' }
        const rows = index.runs.filter((row) =>
          q.history
            ? hub.state === 'offline'
              ? ['finished', 'cancelled'].includes(row.state)
              : !active(row)
            : active(row),
        )
        if (rows.length !== 1 || q.history || q.page) {
          if (!rows.length) return { ...envelope, error: 'no_data', unavailable: index.unavailable }
          const items = rows.map(candidate)
          return render(
            { selectionRequired: true, total: items.length, unavailable: index.unavailable },
            { summary: {}, items },
            hash(items),
          )
        }
        id = rows[0].id
        attempt = rows[0].attempt
        scope = queryScope(name, { ...q, verificationId: id, attempt }, source.workspaceId)
      }
      const detail = await source.records(id, attempt)
      if (!detail || !('snapshot' in detail)) return { ...envelope, error: 'no_data' }
      const { snapshot: s, row } = detail
      if (
        s.bind.workspaceId !== source.workspaceId ||
        s.bind.verificationId !== id ||
        s.bind.attempt !== attempt ||
        row.id !== id ||
        row.attempt !== attempt
      )
        return { error: 'unauthorized' }
      if (q.history && active(row)) return { ...envelope, error: 'no_data' }
      if (hub.state === 'offline' && !['finished', 'cancelled'].includes(s.state))
        return { ...envelope, error: 'offline' }
      const ref = pages.refs(hash(s.bind))
      const ageSec = Math.max(0, Math.floor((now() - s.generatedAt) / 1000))
      const base = {
        ...candidate(row),
        ageSec,
        ...(detail.plan.policy?.graph && { planDigest: s.bind.planDigest, feedbackOnly: true }),
        verified: s.verified,
        version: s.version,
        source:
          hub.state === 'offline'
            ? 'history'
            : row.source === 'import'
              ? 'import'
              : q.history
                ? 'history'
                : 'live',
        origin: row.source,
      }
      const mark = hash([
        s.bind,
        s.activity,
        s.state,
        s.verdict,
        s.freshness,
        s.counts,
        s.failures,
        s.reasons,
        s.cleanupPending,
        s.timeline,
        s.verified,
        hub.state,
      ])
      if (q.after && prior && !prior.expired && prior.mark === mark) {
        if (
          now() >= until ||
          s.state !== 'running' ||
          s.verdict === 'failed' ||
          s.freshness !== 'current' ||
          s.activity.firstFailure
        ) {
          return { changed: false, ageSec, freshness: s.freshness, cursor: q.after }
        }
        await delay(Math.min(300, until - now()), undefined, { signal })
        continue
      }
      if (diagnostic) return render(base, diagnostics(detail, q, ref), mark)
      if (name === 'devhub_impact') {
        const projected = impact(detail, q, ref)
        if (!projected.error && !detail.plan.policy?.graph && source.estimate) {
          const fileId =
            q.entryId ?? (projected.summary.file as { entryId?: string } | undefined)?.entryId
          const path = fileId
            ? detail.plan.files.find((f) => ref('entry', 'file:' + f.pathDigest) === fileId)
                ?.pathDigest
            : undefined
          if (!fileId || path) projected.summary.estimate = await source.estimate(detail, path)
        }
        return render(base, projected, hash([mark, projected.summary.estimate]))
      }
      const projection = verification(detail, q, ref)
      return render({ ...base, firstFailure: firstFailure(detail, ref) }, projection, mark, true)
    }
  }
  return async (name: string, input: unknown, signal?: AbortSignal) => {
    try {
      return await call(name, input, signal)
    } catch {
      return { error: signal?.aborted ? 'cancelled' : 'unavailable' }
    }
  }
}
