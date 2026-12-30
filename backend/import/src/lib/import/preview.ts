/**
 * 预览使用 Phoenix 冻结的计划原文，校验摘要后保存。
 *
 * 任务与修订 -> Phoenix 计划 -> R2 数据集核验 -> 预览存储
 */
import { jsonResponse } from '@groupher/service/http'

import { sha256, type PreviewStore } from './core/preview-store/previewStore'
import { positive, uuid } from './core/workflowInstance'
import type { Dataset } from './threads/docs/dataset'
import { CallbackError, postImport } from './transport/phoenix/attempt'

type FrozenPlan = {
  jobId: string
  planRevision: number
  datasetDigest: string
  plan: Record<string, unknown>
}

/** Verify the authority's exact bytes before storing or using the frozen Plan. */
export const readFrozenPlan = async (jobId: string, planRevision: number, store: PreviewStore) => {
  const result = (await postImport('plan', { jobId, planRevision })) as {
    payload: string
    planDigest: string
    datasetRef: string
  }
  if (typeof result.payload !== 'string' || sha256(result.payload) !== result.planDigest) {
    throw new CallbackError('import_proof_invalid', false)
  }
  const payload = JSON.parse(result.payload) as FrozenPlan
  const match =
    /^import\/previews\/(import-[a-f0-9-]{36}-analyze-[1-9][0-9]*)\/dataset\/manifest\.json$/.exec(
      result.datasetRef,
    )
  if (
    payload.jobId !== jobId ||
    payload.planRevision !== planRevision ||
    !match ||
    !match[1].startsWith('import-' + jobId + '-analyze-')
  ) {
    throw new CallbackError('import_intent_conflict', false)
  }
  const instanceId = match[1]
  const manifest = await store.getManifest(instanceId)
  if (!manifest || sha256(manifest) !== payload.datasetDigest) {
    throw new CallbackError('import_proof_invalid', false)
  }
  const dataset = JSON.parse(manifest) as Dataset
  if (dataset.schemaVersion !== 2 || !Array.isArray(dataset.contents) || !payload.plan) {
    throw new CallbackError('import_proof_invalid', false)
  }
  await store.putReview(jobId, planRevision, result.payload)
  return {
    instanceId,
    plan: payload.plan,
    planDigest: result.planDigest,
    datasetDigest: payload.datasetDigest,
    dataset,
  }
}

/** 校验任务和计划版本，保存经摘要核验的冻结预览。 */
export const savePreview = async (request: Request, store: PreviewStore): Promise<Response> => {
  const input = (await request.json().catch(() => null)) as Record<string, unknown> | null
  if (
    !input ||
    Object.keys(input).length !== 2 ||
    !uuid(input.jobId) ||
    !positive(input.planRevision)
  ) {
    return jsonResponse({ errorCode: 'import_input_invalid', retryable: false }, 400)
  }
  const { jobId, planRevision } = input
  try {
    const { planDigest } = await readFrozenPlan(jobId, planRevision, store)
    return jsonResponse({ jobId, planRevision, planDigest }, 200)
  } catch (error) {
    if (error instanceof CallbackError && !error.retryable) {
      return jsonResponse({ errorCode: error.code, retryable: false }, 409)
    }
    return jsonResponse({ errorCode: 'import_dispatch_unavailable', retryable: true }, 503)
  }
}
