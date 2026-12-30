/**
 * 封装 Worker 与 Phoenix 之间的导入回调和完成凭据。
 *
 * 工作流尝试 -> 服务认证 -> 领取、上传或结果回调
 */
import { createHmac } from 'node:crypto'

import { GROUPHER_USER_AUTHORIZATION_HEADER } from '@groupher/contracts/headers'
import { createServiceAuthClientFromEnv, type TServiceAuthClient } from '@groupher/service/auth'

import { bounded, type ArchiveTrace } from '../../archiveDiagnostics'
import { sha256 } from '../../core/preview-store/previewStore'
import { decodeDispatch, workflowInstanceId, type Dispatch } from '../../core/workflowInstance'
import { supportedPng } from '../../threads/docs/contracts/nativePackagePng'

export type GitHubSource = { platform: 'github'; repo: string; branch: string; contentRoot: string }
export type ArchiveSource = {
  platform: 'archive'
  artifactRef: string
  digest: string
  sourceKey: string
}
export type Source = GitHubSource | ArchiveSource

type Claim = { claimed: true; source: Source; expiresAt: string }
export type DatasetReceipt = {
  datasetRef: string
  datasetDigest: string
  sourceRevision: string
  manifest: string
}
export type Attempt = Dispatch & { instanceId: string }

export class CallbackError extends Error {
  constructor(
    readonly code: string,
    readonly retryable: boolean,
  ) {
    super(code)
  }
}

/** 核对派发参数与实际实例 ID，拒绝错配的尝试。 */
export const attemptFor = (payload: unknown, instanceId: string): Attempt => {
  const key = decodeDispatch(payload)
  if (!key || workflowInstanceId(key) !== instanceId) {
    throw new CallbackError('import_input_invalid', false)
  }
  return { ...key, instanceId }
}

/** 按实例 ID、清单引用、摘要和来源修订的顺序签署 JSON 数组。 */
export const completionProof = (
  secret: string,
  instanceId: string,
  { datasetRef, datasetDigest, sourceRevision }: DatasetReceipt,
): string => {
  if (!secret?.trim()) throw new CallbackError('import_dispatch_unavailable', true)
  const message = JSON.stringify([instanceId, datasetRef, datasetDigest, sourceRevision])
  return createHmac('sha256', secret).update(message).digest('hex')
}

let auth: TServiceAuthClient | undefined

const post = async (
  path: string,
  body: BodyInit,
  headers: Record<string, string>,
  trace?: ArchiveTrace,
): Promise<unknown> =>
  bounded(async (signal) => {
    auth ??= createServiceAuthClientFromEnv()
    const token = await auth.getToken({
      resource: process.env.SERVICE_AUTH_PHOENIX_RESOURCE || 'https://api.groupher.com/import',
      scopes: ['import:write'],
    })
    const endpoint = process.env.PHOENIX_GRAPHQL_ENDPOINT
    if (!endpoint) throw new CallbackError('import_dispatch_unavailable', true)
    headers.Authorization = 'Bearer ' + token
    const response = await fetch(new URL('/internal/import/' + path, endpoint), {
      method: 'POST',
      headers,
      body,
      redirect: 'manual',
      signal,
    })
    trace?.record('headers', response.status)
    if (response.status >= 300 && response.status < 400) {
      trace?.record('redirect', response.status)
      void response.body?.cancel().catch(() => undefined)
      throw new CallbackError('import_dispatch_unavailable', true)
    }
    const result = (await response.json().catch(() => null)) as {
      errorCode?: string
      retryable?: boolean
    } | null
    if (response.status !== 200) {
      throw new CallbackError(
        result?.errorCode ?? 'import_dispatch_unavailable',
        result?.retryable ?? response.status >= 500,
      )
    }
    if (!result || typeof result !== 'object' || Array.isArray(result)) {
      throw new CallbackError('import_dispatch_unavailable', true)
    }
    return result
  })

/** 向 Phoenix 导入端点发送 JSON，可同时携带用户委托凭据。 */
export const postImport = async (
  path:
    | 'claim'
    | 'complete'
    | 'fail'
    | 'archive'
    | 'archive/authorize'
    | 'plan'
    | 'resume'
    | 'stage'
    | 'apply',
  input: Record<string, unknown>,
  backendToken?: string,
  trace?: ArchiveTrace,
): Promise<unknown> => {
  const headers: Record<string, string> = { 'Content-Type': 'application/json' }
  if (backendToken) headers[GROUPHER_USER_AUTHORIZATION_HEADER] = 'Bearer ' + backendToken
  return post(path, JSON.stringify(input), headers, trace)
}

export type AssetIdentity = Extract<Attempt, { phase: 'apply' }> & {
  planDigest: string
  datasetDigest: string
  targetKey: string
  contentKey: string
  assetKey: string
}

/** The body contains only the original image. The signed service context stays in headers. */
export const uploadAsset = async (identity: AssetIdentity, bytes: ArrayBuffer, digest: string) => {
  if (sha256(new Uint8Array(bytes)) !== digest)
    throw new CallbackError('import_proof_invalid', false)
  const header = JSON.stringify(identity).replace(
    /[^\x20-\x7e]/g,
    (value) => '\\u' + value.charCodeAt(0).toString(16).padStart(4, '0'),
  )
  if (header.length > 4096 || !bytes.byteLength || bytes.byteLength > 10 * 1024 * 1024) {
    throw new CallbackError('import_input_invalid', false)
  }
  if (!supportedPng(new Uint8Array(bytes))) throw new CallbackError('import_input_invalid', false)
  const result = (await post('assets', bytes, {
    'Content-Type': 'application/octet-stream',
    'x-import-asset': header,
  })) as { assetKey: string; digest: string; sizeBytes: number; assetPublicRef: string }
  if (
    result.assetKey !== identity.assetKey ||
    result.digest !== digest ||
    result.sizeBytes !== bytes.byteLength ||
    !/^asset_[a-zA-Z0-9_-]{1,74}$/.test(result.assetPublicRef)
  ) {
    throw new CallbackError('import_proof_invalid', false)
  }
  return result.assetPublicRef
}

/** 领取分析尝试，核对有效期及 GitHub 或原生归档来源。 */
export const claimAttempt = async (attempt: Attempt, trace?: ArchiveTrace): Promise<Claim> => {
  const claim = (await postImport('claim', attempt, undefined, trace)) as Claim
  if (claim.claimed !== true || !claim.source || !Number.isFinite(Date.parse(claim.expiresAt))) {
    throw new CallbackError('import_attempt_stale', false)
  }
  if (claim.source.platform === 'archive') {
    const { artifactRef, digest, sourceKey } = claim.source
    if (
      !/^import\/uploads\/[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}\.zip$/.test(artifactRef) ||
      !/^[a-f0-9]{64}$/.test(digest) ||
      typeof sourceKey !== 'string' ||
      !/^[A-Za-z0-9_.-]{1,128}$/.test(sourceKey)
    ) {
      throw new CallbackError('import_input_invalid', false)
    }
    return claim
  }
  const { platform, repo, branch, contentRoot } = claim.source
  if (
    platform !== 'github' ||
    ![repo, branch, contentRoot].every((value) => typeof value === 'string' && value.trim())
  ) {
    throw new CallbackError('import_input_invalid', false)
  }
  return claim
}

/** 签署分析回执并提交清单和来源修订。 */
export const completeAttempt = async (
  attempt: Attempt,
  receipt: DatasetReceipt,
  secret: string,
) => {
  const proof = completionProof(secret, attempt.instanceId, receipt)
  await postImport('complete', { ...attempt, ...receipt, completionProof: proof })
}

/** 通知 Phoenix 本次尝试的错误码及是否可重试。 */
export const failAttempt = async (attempt: Attempt, errorCode: string, retryable: boolean) => {
  await postImport('fail', { ...attempt, errorCode, retryable })
}
