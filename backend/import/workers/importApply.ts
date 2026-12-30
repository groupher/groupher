/**
 * 单元工作流按冻结计划恢复正文和图片引用，分批暂存并提交。
 *
 * 领取单元 -> 验证计划与授权 -> 暂存缺件 -> 提交单元
 */
/// <reference types="@cloudflare/workers-types" />

import type { R2Bucket } from '@cloudflare/workers-types'
import { canonicalizeValue } from '@groupher/rich-editor/node'
import type { WorkflowEvent, WorkflowStep } from 'cloudflare:workers'
import { NonRetryableError } from 'cloudflare:workflows'

import { createR2PreviewStore } from '../src/lib/import/core/preview-store/cloudflare'
import { sha256, type PreviewStore } from '../src/lib/import/core/preview-store/previewStore'
import type { Dispatch } from '../src/lib/import/core/workflowInstance'
import { readFrozenPlan } from '../src/lib/import/preview'
import type { DatasetContent } from '../src/lib/import/threads/docs/dataset'
import { publishSource } from '../src/lib/import/threads/docs/publisher'
import {
  rebuildReferences,
  type ResolvedReferences,
} from '../src/lib/import/threads/docs/rebuildReferences'
import {
  attemptFor,
  CallbackError,
  failAttempt,
  postImport,
  uploadAsset,
  type Attempt,
} from '../src/lib/import/transport/phoenix/attempt'

type TUnit = Extract<Attempt, { phase: 'apply' }>
type TExecution = TUnit & { planDigest: string; datasetDigest: string }
type TPlan = {
  conflicts: unknown[]
  units: Array<{ unitId: string; targetKeys: string[] }>
  operations: Array<{
    targetKey: string
    contentKey: string
    contentDecision: string
    decision: string
  }>
}
type TClaim = {
  claimed: boolean
  expiresAt: string
  planDigest: string
  datasetDigest: string
  datasetRef: string
  references?: Record<string, ResolvedReferences>
}
type TCounts = { total: number; ready: number; skipped: number; failed: number; pending: number }
type TProgress = Pick<TUnit, 'jobId' | 'unitId' | 'attempt' | 'planRevision'> & { counts: TCounts }
type TResume = TProgress & { pendingKeys: string[] }
type TStage = TProgress & { staged: string[]; replayed: string[] }
type TStageItem = { contentKey: string; sourceDigest: string } & (
  | { bodyBag: unknown }
  | { skipped: { code: 'content_too_large' } }
  | { failed: { code: string; message: string; stage: 'source' | 'conversion' | 'validation' } }
)

const maxBatchBytes = 6 * 1024 * 1024
const digest = (value: unknown) => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value)
const invalid = () => new NonRetryableError('import_intent_conflict')

const publicErrors = new Set([
  'import_input_invalid',
  'import_service_principal_invalid',
  'import_forbidden',
  'import_job_not_found',
  'import_attempt_unknown',
  'import_attempt_stale',
  'import_intent_conflict',
  'import_job_not_ready',
  'import_proof_invalid',
  'import_quota_exceeded',
  'import_dispatch_unavailable',
])

function trace(unit: TUnit, stage: string, status: string, error?: unknown) {
  const { jobId, unitId, planRevision, attempt } = unit
  const code =
    error instanceof CallbackError
      ? error.code
      : error instanceof NonRetryableError
        ? error.message
        : undefined
  const category =
    error instanceof CallbackError
      ? 'callback'
      : error instanceof NonRetryableError
        ? 'rejected'
        : error instanceof TypeError
          ? 'transport_or_type'
          : error instanceof Error && error.name === 'TimeoutError'
            ? 'timeout'
            : error instanceof Error && error.name === 'AbortError'
              ? 'aborted'
              : 'unknown'
  console.info('[import] apply unit', {
    jobId,
    unitId,
    planRevision,
    attempt,
    stage,
    status,
    ...(error === undefined
      ? {}
      : {
          category,
          code: code && publicErrors.has(code) ? code : 'import_workflow_failed',
          retryable:
            error instanceof CallbackError
              ? error.retryable
              : !(error instanceof NonRetryableError),
        }),
  })
}

async function callback<T>(action: () => Promise<T>) {
  try {
    return await action()
  } catch (error) {
    if (error instanceof CallbackError && !error.retryable) throw new NonRetryableError(error.code)
    throw error
  }
}

async function frozenUnit(store: PreviewStore, unit: TUnit, claim: TClaim) {
  const frozen = await readFrozenPlan(unit.jobId, unit.planRevision, store)
  const { instanceId, planDigest, datasetDigest, dataset } = frozen
  const plan = frozen.plan as TPlan
  if (
    claim.planDigest !== planDigest ||
    claim.datasetDigest !== datasetDigest ||
    claim.datasetRef !== 'import/previews/' + instanceId + '/dataset/manifest.json' ||
    !Array.isArray(plan.conflicts) ||
    plan.conflicts.length ||
    !Array.isArray(plan.units) ||
    !Array.isArray(plan.operations) ||
    dataset.codecVersion !== 'plate-v1'
  )
    throw invalid()
  const units = plan.units.filter((item) => item.unitId === unit.unitId)
  if (units.length !== 1 || !Array.isArray(units[0].targetKeys)) throw invalid()
  const targets = new Set(units[0].targetKeys)
  const keys = new Map<string, Set<string>>()
  for (const operation of plan.operations) {
    if (
      !targets.has(operation.targetKey) ||
      operation.decision === 'skip' ||
      !['create', 'update'].includes(operation.contentDecision)
    )
      continue
    if (typeof operation.contentKey !== 'string' || !operation.contentKey) throw invalid()
    const targetsForBody = keys.get(operation.contentKey) ?? new Set<string>()
    targetsForBody.add(operation.targetKey)
    keys.set(operation.contentKey, targetsForBody)
  }
  const contents = new Map<string, DatasetContent>()
  for (const item of dataset.contents) {
    if (
      typeof item.contentKey !== 'string' ||
      !item.contentKey ||
      contents.has(item.contentKey) ||
      !digest(item.sourceDigest) ||
      !digest(item.normalizedContentDigest) ||
      item.bodyRef !== 'bodies/' + sha256(item.contentKey) + '.json'
    )
      throw invalid()
    contents.set(item.contentKey, item)
  }
  const selected = [...keys].map(([key, targetKeys]) => {
    const content = contents.get(key)
    if (!content) throw invalid()
    return {
      contentKey: key,
      sourceDigest: content.sourceDigest,
      bodyRef: content.bodyRef,
      normalizedContentDigest: content.normalizedContentDigest,
      needsReferences: content.links.length > 0 || content.assetKeys.length > 0,
      targetKeys: [...targetKeys],
      assets: content.assetKeys.map((assetKey) => {
        const asset = dataset.assets.find((item) => item.assetKey === assetKey)
        if (
          !asset ||
          !digest(asset.digest) ||
          !asset.path ||
          asset.path
            .split('/')
            .some((segment) => !segment || segment === '..' || segment === '.') ||
          asset.path.includes('\\')
        )
          throw invalid()
        return asset
      }),
    }
  })
  return { execution: { ...unit, planDigest, datasetDigest }, contents: selected, instanceId }
}

function checkProgress(progress: TProgress, unit: TUnit, total: number) {
  const { counts } = progress
  if (
    progress.jobId !== unit.jobId ||
    progress.planRevision !== unit.planRevision ||
    progress.unitId !== unit.unitId ||
    progress.attempt !== unit.attempt ||
    counts?.total !== total ||
    ![counts.pending, counts.ready, counts.failed, counts.skipped].every(
      (n) => Number.isSafeInteger(n) && n >= 0,
    ) ||
    counts.pending + counts.ready + counts.failed + counts.skipped !== total
  )
    throw invalid()
  if (counts.failed || counts.skipped) throw new NonRetryableError('import_job_not_ready')
}

type TContent = Awaited<ReturnType<typeof frozenUnit>>['contents'][number]

async function uploadAssets(
  artifacts: R2Bucket,
  execution: TExecution,
  instanceId: string,
  content: TContent,
  references: ResolvedReferences,
) {
  const assets = new Map(Object.entries(references.assets))
  for (const asset of content.assets) {
    const object = await artifacts.get(
      'import/previews/' + instanceId + '/dataset/package/' + asset.path,
    )
    if (!object || object.size < 1 || object.size > 10 * 1024 * 1024) throw invalid()
    const bytes = await object.arrayBuffer()
    if (sha256(new Uint8Array(bytes)) !== asset.digest || bytes.byteLength !== object.size)
      throw invalid()
    for (const targetKey of content.targetKeys) {
      const input = {
        ...execution,
        targetKey,
        contentKey: content.contentKey,
        assetKey: asset.assetKey,
      }
      const ref = await callback(() => uploadAsset(input, bytes, asset.digest))
      const expected = assets.get(asset.assetKey)
      if (expected !== undefined && expected !== ref) throw invalid()
      assets.set(asset.assetKey, ref)
    }
  }
  return Object.fromEntries(assets)
}

// 原生包中的 assetKey 在授权前尚不是编辑器图片节点，按 Dataset 的原始语义编码核对摘要。
function canonicalImageSource(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(canonicalImageSource)
  if (!value || typeof value !== 'object') return value
  const object = value as Record<string, unknown>
  return Object.fromEntries(
    Object.keys(object)
      .sort()
      .filter((key) => key !== 'id' && key !== '_id')
      .map((key) => [key, canonicalImageSource(object[key])]),
  )
}

async function prepare(
  store: PreviewStore,
  artifacts: R2Bucket,
  execution: TExecution,
  instanceId: string,
  content: TContent,
  references?: ResolvedReferences,
): Promise<TStageItem> {
  const { contentKey, sourceDigest, bodyRef, normalizedContentDigest } = content
  const identity = { contentKey, sourceDigest }
  const body = await store.getBody(instanceId, bodyRef)
  if (!body) {
    return {
      ...identity,
      failed: { code: 'missing_body', message: '缺少冻结正文', stage: 'source' },
    }
  }
  try {
    if (
      sha256(
        JSON.stringify(
          content.assets.length ? canonicalImageSource(body) : canonicalizeValue(body),
        ),
      ) !== normalizedContentDigest
    ) {
      return {
        ...identity,
        failed: { code: 'body_digest_mismatch', message: '正文摘要不符', stage: 'validation' },
      }
    }
  } catch {
    return {
      ...identity,
      failed: { code: 'invalid_body', message: '正文格式无效', stage: 'validation' },
    }
  }
  if (content.needsReferences && !references) {
    return {
      ...identity,
      failed: {
        code: 'unresolved_reference',
        message: '缺少授权链接或图片引用',
        stage: 'validation',
      },
    }
  }
  const refs = references ?? { links: [], assets: {} }
  const assets = await uploadAssets(artifacts, execution, instanceId, content, refs)
  let resolved: unknown
  try {
    resolved = rebuildReferences(body, { ...refs, assets })
  } catch {
    return {
      ...identity,
      failed: {
        code: 'unresolved_reference',
        message: '缺少授权链接或图片引用',
        stage: 'validation',
      },
    }
  }
  const result = await publishSource(contentKey, resolved)
  if ('failed' in result) {
    return {
      ...identity,
      failed: { code: 'conversion_failed', message: '正文转换失败', stage: 'conversion' },
    }
  }
  return 'skipped' in result
    ? { ...identity, skipped: result.skipped }
    : { ...identity, bodyBag: result.bodyBag }
}

/** 每个 Workflow 步骤仅处理本批，正文和凭据不进入步骤输出。 */
async function stageBatch(
  store: PreviewStore,
  artifacts: R2Bucket,
  execution: TExecution,
  instanceId: string,
  contents: TContent[],
  references: TClaim['references'],
  total: number,
) {
  const items: TStageItem[] = []
  for (const content of contents) {
    const item = await prepare(
      store,
      artifacts,
      execution,
      instanceId,
      content,
      references?.[content.contentKey],
    )
    if (
      Buffer.byteLength(JSON.stringify({ ...execution, items: [...items, item] })) > maxBatchBytes
    ) {
      if (!items.length) throw invalid()
      break
    }
    items.push(item)
  }
  trace(execution, 'stage', 'sending')
  const result = (await callback(() => postImport('stage', { ...execution, items }))) as TStage
  trace(execution, 'stage', 'received')
  checkProgress(result, execution, total)
  if (!Array.isArray(result.staged) || !Array.isArray(result.replayed)) throw invalid()
  const accepted = [...result.staged, ...result.replayed]
  if (
    accepted.length !== items.length ||
    new Set(accepted).size !== accepted.length ||
    items.some((item) => !accepted.includes(item.contentKey))
  )
    throw invalid()
  trace(execution, 'stage', result.counts.pending === 0 ? 'ready' : 'pending')
  return { processed: items.length, pending: result.counts.pending }
}

/** 领取后依据 Phoenix 的缺失项续传。提交响应丢失时只重放同一单元请求。 */
export async function runImportApply(
  event: WorkflowEvent<Dispatch>,
  step: WorkflowStep,
  artifacts: R2Bucket,
) {
  let attempt: Attempt
  try {
    attempt = attemptFor(event.payload, event.instanceId)
  } catch {
    throw new NonRetryableError('import_input_invalid')
  }
  if (
    attempt.phase !== 'apply' ||
    attempt.jobId !== attempt.jobId.toLowerCase() ||
    attempt.unitId !== attempt.unitId.toLowerCase()
  )
    throw new NonRetryableError('import_input_invalid')
  trace(attempt, 'claim', 'enter')
  const claim = await step.do('claim import unit', async () => {
    const result = (await callback(() => postImport('claim', attempt))) as TClaim
    if (
      result.claimed !== true ||
      !digest(result.planDigest) ||
      !digest(result.datasetDigest) ||
      typeof result.datasetRef !== 'string'
    )
      throw invalid()
    return result
  })
  if (!(Date.parse(claim.expiresAt) > Date.now()))
    throw new NonRetryableError('import_attempt_stale')
  trace(attempt, 'claim', 'accepted')
  const store = createR2PreviewStore(artifacts)
  const { jobId, planRevision } = attempt
  let execution: TExecution
  let stage = 'plan'
  try {
    const unit = await step.do('read frozen import plan', () =>
      callback(() => frozenUnit(store, attempt, claim)),
    )
    execution = unit.execution
    const contents = new Map(unit.contents.map((content) => [content.contentKey, content]))
    stage = 'resume'
    const resume = await step.do('resume import unit', async () => {
      const result = (await callback(() => postImport('resume', execution))) as TResume
      checkProgress(result, execution, contents.size)
      if (
        !Array.isArray(result.pendingKeys) ||
        result.pendingKeys.length !== result.counts.pending ||
        new Set(result.pendingKeys).size !== result.pendingKeys.length ||
        result.pendingKeys.some((key) => !contents.has(key))
      )
        throw invalid()
      return result.pendingKeys
    })
    trace(attempt, 'resume', resume.length ? 'pending' : 'ready')
    stage = 'stage'
    let offset = 0
    while (offset < resume.length) {
      const batch = resume.slice(offset, offset + 4).map((key) => contents.get(key)!)
      const result = await step.do('stage import batch ' + offset, () =>
        stageBatch(
          store,
          artifacts,
          execution,
          unit.instanceId,
          batch,
          claim.references,
          contents.size,
        ),
      )
      offset += result.processed
      if (result.pending !== resume.length - offset) throw invalid()
    }
  } catch (error) {
    trace(attempt, stage, 'failed', error)
    const retryable = !(error instanceof NonRetryableError)
    const code = error instanceof NonRetryableError ? error.message : 'import_workflow_failed'
    if (
      ![
        'import_forbidden',
        'import_attempt_stale',
        'import_attempt_unknown',
        'import_job_not_found',
        'import_service_principal_invalid',
      ].includes(code)
    ) {
      await step.do('record import unit failure', () =>
        callback(() => failAttempt(attempt, code, retryable)),
      )
    }
    throw error
  }
  // 提交响应丢失时仅重放原执行身份，不能将已提交单元改记失败。
  trace(attempt, 'apply', 'scheduled')
  await step.do('apply import unit', async () => {
    trace(attempt, 'apply', 'enter')
    try {
      const receipt = (await callback(() => postImport('apply', execution))) as TUnit
      trace(attempt, 'apply', 'received')
      if (
        receipt.jobId !== jobId ||
        receipt.planRevision !== planRevision ||
        receipt.unitId !== attempt.unitId ||
        receipt.attempt !== attempt.attempt
      )
        throw invalid()
      trace(attempt, 'apply', 'accepted')
    } catch (error) {
      trace(attempt, 'apply', 'failed', error)
      throw error
    }
  })
}
