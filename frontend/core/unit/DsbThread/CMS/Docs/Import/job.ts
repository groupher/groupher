import {
  DECISIONS,
  type TImportDecision,
  type TImportJob,
  type TImportPlan,
  type TImportSource,
  type TImportTarget,
  type TImportUnit,
  type TUnitCounts,
} from './spec'

const safePath = (path: string) =>
  !path.includes('\\') &&
  !path.includes('\0') &&
  path.split('/').every((part) => !!part && part !== '.' && part !== '..')

/** Only a public repository identity is sent to Phoenix. */
export function githubSource(
  url: string,
  branch: string,
  contentRoot: string,
): TImportSource | null {
  const match = /^https:\/\/github\.com\/([a-z0-9-]+)\/([a-z0-9_.-]+)\/?$/i.exec(url.trim())
  const repo = match?.[2]?.replace(/\.git$/i, '')
  const root = contentRoot.trim()
  const ref = branch.trim()
  if (!match || !repo || repo === '.' || repo === '..') return null
  if (!/^[a-z0-9_/-][a-z0-9_./-]*$/i.test(ref) || !safePath(ref)) return null
  if (root !== '.' && !safePath(root)) return null
  return {
    platform: 'github',
    repo: `${match[1]}/${repo}`.toLowerCase(),
    branch: ref,
    contentRoot: root,
  }
}

/** Pending commands survive a lost response or a reload in this tab. */
export function pendingCommand(
  accountScope: string,
  community: string,
  intent:
    | TImportSource
    | { connectionId: string; version: string; disconnect: boolean }
    | {
        jobId: string
        planRevision?: number
        retryGeneration?: string
        decisions?: TImportDecision[]
      },
  createId: () => string,
) {
  const key = JSON.stringify(['docs-import', accountScope, community, intent])
  const commandId = sessionStorage.getItem(key) || createId()
  sessionStorage.setItem(key, commandId)
  return { commandId, clear: () => sessionStorage.removeItem(key) }
}

/** 判断任务是否仍在分析、处理或提交阶段，供客户端决定是否继续轮询。 */
export const isActiveJob = (status: string) =>
  status === 'analyzing' || status === 'processing' || status === 'applying'

type Projection = Omit<TImportJob, 'progress' | 'targets' | 'sourceCollections' | 'plan'> & {
  progress: unknown
  targets: unknown[]
  sourceCollections: unknown
  plan: unknown
}

const record = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value)

function target(value: unknown): TImportTarget {
  if (record(value) && typeof value.targetKey === 'string') {
    const { targetKey, existingCollectionId, newCollectionSpec, sourceCollectionKeys } = value
    if (
      !Array.isArray(sourceCollectionKeys) ||
      !sourceCollectionKeys.every((key) => typeof key === 'string')
    ) {
      throw new Error('INVALID_IMPORT_TARGET')
    }
    if (typeof existingCollectionId === 'string' && newCollectionSpec == null) {
      return { targetKey, existingCollectionId, sourceCollectionKeys }
    }
    if (existingCollectionId == null && record(newCollectionSpec)) {
      const { name, slug, requestKey } = newCollectionSpec
      if (typeof name === 'string' && typeof slug === 'string' && typeof requestKey === 'string') {
        return { targetKey, sourceCollectionKeys, newCollectionSpec: { name, slug, requestKey } }
      }
    }
  }
  throw new Error('INVALID_IMPORT_TARGET')
}

/** 仅保留可展示的相对路径或身份键。例如 docs/intro.md 可显示，含查询参数的链接返回 undefined。 */
export function safeDiagnostic(value: unknown) {
  return typeof value === 'string' &&
    value.length <= 1024 &&
    safePath(value) &&
    !/[:?#@\p{Cc}\p{Cf}]/u.test(value)
    ? value
    : undefined
}

function fingerprint(value: unknown) {
  if (typeof value === 'string' && /^[a-f0-9]{64}$/i.test(value)) return value
  if (!record(value)) return null
  const entries = Object.entries(value).sort(([a], [b]) => a.localeCompare(b))
  return entries.every(([, digest]) => typeof digest === 'string' && /^[a-f0-9]{64}$/i.test(digest))
    ? JSON.stringify(entries)
    : null
}

function comparisonPart(value: unknown) {
  if (!record(value)) throw new Error('INVALID_IMPORT_COMPARISON')
  return {
    base: fingerprint(value.base),
    source: fingerprint(value.source),
    local: fingerprint(value.local),
  }
}

function decodePlan(value: unknown): TImportJob['plan'] {
  if (value === null) return null
  if (
    !record(value) ||
    !Array.isArray(value.units) ||
    !Array.isArray(value.operations) ||
    !Array.isArray(value.conflicts) ||
    !Array.isArray(value.decisions)
  )
    throw new Error('INVALID_IMPORT_PLAN')

  const units = value.units.map((item) => {
    if (
      !record(item) ||
      typeof item.unitId !== 'string' ||
      !Array.isArray(item.targetKeys) ||
      !item.targetKeys.every((key) => typeof key === 'string')
    ) {
      throw new Error('INVALID_IMPORT_UNIT')
    }
    const dependencies: TImportUnit['dependencies'] = Array.isArray(item.dependencies)
      ? item.dependencies.map((edge) => {
          if (
            !record(edge) ||
            typeof edge.fromTargetKey !== 'string' ||
            typeof edge.toTargetKey !== 'string' ||
            typeof edge.key !== 'string' ||
            (edge.kind !== 'link' && edge.kind !== 'content')
          )
            throw new Error('INVALID_IMPORT_DEPENDENCY')
          const { fromTargetKey, toTargetKey, key } = edge
          return { fromTargetKey, toTargetKey, dependencyType: edge.kind, key }
        })
      : []
    return { unitId: item.unitId, targetKeys: item.targetKeys, dependencies }
  })
  const decisions = value.decisions.map((item): TImportDecision => {
    if (!record(item) || typeof item.targetKey !== 'string')
      throw new Error('INVALID_IMPORT_DECISION')
    const action = DECISIONS.find((option) => option === item.action)
    if (
      action &&
      typeof item.contentKey === 'string' &&
      item.contentKey &&
      item.sourceCollectionKey == null &&
      item.nodeKey == null
    ) {
      return { targetKey: item.targetKey, contentKey: item.contentKey, action }
    }
    if (
      item.contentKey == null &&
      typeof item.sourceCollectionKey === 'string' &&
      item.sourceCollectionKey &&
      typeof item.nodeKey === 'string' &&
      item.nodeKey &&
      (action === 'keepLocal' || action === 'useSource')
    ) {
      return {
        targetKey: item.targetKey,
        sourceCollectionKey: item.sourceCollectionKey,
        nodeKey: item.nodeKey,
        action,
      }
    }
    throw new Error('INVALID_IMPORT_DECISION')
  })
  const operations = value.operations.map((item) => {
    if (
      !record(item) ||
      typeof item.targetKey !== 'string' ||
      typeof item.sourceCollectionKey !== 'string' ||
      typeof item.nodeKey !== 'string' ||
      typeof item.operation !== 'string'
    )
      throw new Error('INVALID_IMPORT_OPERATION')
    return {
      targetKey: item.targetKey,
      sourceCollectionKey: item.sourceCollectionKey,
      nodeKey: item.nodeKey,
      contentKey: typeof item.contentKey === 'string' ? item.contentKey : null,
      operation: item.operation,
      ...(typeof item.shared === 'boolean' && { shared: item.shared }),
      ...(item.mappingConfirmation === true && { mappingConfirmation: true }),
      ...(record(item.retained) && {
        retained: {
          contentDecision: item.retained.contentDecision === 'keepLocal' ? 'keepLocal' : null,
          navigationDecision: item.retained.navigationDecision === 'keepLocal' ? 'keepLocal' : null,
        },
      }),
      ...(record(item.comparison) && {
        comparison: {
          body: comparisonPart(item.comparison.body),
          navigation: comparisonPart(item.comparison.navigation),
          assets: comparisonPart(item.comparison.assets),
        },
      }),
      ...(typeof item.parentKey === 'string' || item.parentKey === null
        ? { parentKey: item.parentKey }
        : {}),
      ...(typeof item.index === 'number' && Number.isSafeInteger(item.index) && item.index >= 0
        ? { index: item.index }
        : {}),
      ...(typeof item.pinSkipped === 'boolean' && { pinSkipped: item.pinSkipped }),
      ...(typeof item.orderNormalized === 'boolean' && { orderNormalized: item.orderNormalized }),
      ...(typeof item.nodeType === 'string' && { nodeType: item.nodeType }),
      decision: typeof item.decision === 'string' ? item.decision : null,
      contentDecision: typeof item.contentDecision === 'string' ? item.contentDecision : null,
      navigationDecision:
        typeof item.navigationDecision === 'string' ? item.navigationDecision : null,
    }
  })
  const conflicts = value.conflicts.map((item): TImportPlan['conflicts'][number] => {
    if (!record(item)) throw new Error('INVALID_IMPORT_CONFLICT')
    const code = item.code
    if (typeof code !== 'string') throw new Error('INVALID_IMPORT_CONFLICT')
    return {
      targetKey: typeof item.targetKey === 'string' ? item.targetKey : null,
      contentKey: typeof item.contentKey === 'string' ? item.contentKey : null,
      code,
      ...(item.dimension === 'content' || item.dimension === 'navigation'
        ? { dimension: item.dimension }
        : {}),
      ...(typeof item.path === 'string' &&
        safePath(item.path) &&
        !/[:?#@\p{Cc}\p{Cf}]/u.test(item.path) && { path: item.path }),
      ...(typeof item.sourceCollectionKey === 'string' && {
        sourceCollectionKey: item.sourceCollectionKey,
      }),
      ...(typeof item.nodeKey === 'string' && { nodeKey: item.nodeKey }),
      ...(typeof item.unitId === 'string' && { unitId: item.unitId }),
      ...(record(item.reference) && {
        reference: {
          sourceCollectionKey: safeDiagnostic(item.reference.sourceCollectionKey),
          nodeKey: safeDiagnostic(item.reference.nodeKey),
          contentKey: safeDiagnostic(item.reference.contentKey),
        },
      }),
      ...(item.resolution === 'skip' && { resolution: 'skip' as const }),
      ...(item.resolution === 'fixSource' && { resolution: 'fixSource' as const }),
    }
  })
  const warnings = Array.isArray(value.warnings)
    ? value.warnings.map((item) => {
        if (!record(item) || typeof item.code !== 'string')
          throw new Error('INVALID_IMPORT_WARNING')
        return {
          code: item.code,
          reason: safeDiagnostic(item.reason),
          path: safeDiagnostic(item.path),
          targetKey: safeDiagnostic(item.targetKey),
          sourceCollectionKey: safeDiagnostic(item.sourceCollectionKey),
          nodeKey: safeDiagnostic(item.nodeKey),
        }
      })
    : []
  return { units, operations, conflicts, decisions, warnings }
}

function counts(value: unknown): TUnitCounts {
  if (!record(value)) throw new Error('INVALID_IMPORT_PROGRESS')
  const { total, pending, ready, failed, skipped } = value
  const valid = (item: unknown): item is number =>
    typeof item === 'number' && Number.isSafeInteger(item) && item >= 0
  if (
    !valid(total) ||
    !valid(pending) ||
    !valid(ready) ||
    !valid(failed) ||
    !valid(skipped) ||
    pending + ready + failed + skipped !== total
  ) {
    throw new Error('INVALID_IMPORT_PROGRESS')
  }
  return { total, pending, ready, failed, skipped }
}

/** 校验任务投影中的计数、来源集合、目标映射和计划，拒绝不符合合同的数据。 */
export function decodeJob(value: Projection): TImportJob {
  if (!record(value.progress)) throw new Error('INVALID_IMPORT_PROGRESS')
  const progress: TImportJob['progress'] = {}
  if (value.progress.bodies !== undefined) progress.bodies = counts(value.progress.bodies)
  if (value.progress.units !== undefined) {
    if (!record(value.progress.units)) throw new Error('INVALID_IMPORT_PROGRESS')
    progress.units = Object.fromEntries(
      Object.entries(value.progress.units).map(([id, item]) => [id, counts(item)]),
    )
  }
  if (!Array.isArray(value.sourceCollections)) throw new Error('INVALID_IMPORT_SOURCE')
  const sourceCollections = value.sourceCollections.map((item) => {
    if (
      !record(item) ||
      typeof item.sourceCollectionKey !== 'string' ||
      typeof item.title !== 'string' ||
      typeof item.slug !== 'string'
    ) {
      throw new Error('INVALID_IMPORT_SOURCE')
    }
    return { sourceCollectionKey: item.sourceCollectionKey, title: item.title, slug: item.slug }
  })
  return {
    ...value,
    progress,
    sourceCollections,
    plan: decodePlan(value.plan),
    targets: value.targets.map(target),
  }
}

/** 仅允许审核中已有有效修订、包含执行单元且无冲突的任务进入确认步骤。 */
export function canConfirmJob(job: TImportJob): boolean {
  return (
    job.status === 'reviewing' &&
    job.planRevision > 0 &&
    !!job.plan?.units.length &&
    job.plan.conflicts.length === 0
  )
}
