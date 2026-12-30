/**
 * 负责原生归档上传和清单内文件的受控读取。
 *
 * 上传授权 -> ZIP 校验 -> R2 存储 -> Phoenix 登记
 */
import { createHmac, randomUUID } from 'node:crypto'

import type { R2Bucket } from '@cloudflare/workers-types'
import { jsonResponse } from '@groupher/service/http'

import { ArchiveTrace, bounded, isTimeout } from './archiveDiagnostics'
import { sha256 } from './core/preview-store/previewStore'
import { decodeDispatch, workflowInstanceId } from './core/workflowInstance'
import {
  decodeNativeZip,
  NativePackageError,
  packageLimits,
} from './threads/docs/contracts/nativePackage'
import { checkPath, parsePackageJson } from './threads/docs/contracts/nativePackageInput'
import { decodeManifest } from './threads/docs/contracts/nativePackageManifest'
import { CallbackError, postImport } from './transport/phoenix/attempt'

const rejected = (status: number, errorCode = 'import_input_invalid') =>
  jsonResponse({ errorCode, retryable: status === 503 }, status)

const readZip = async (request: Request, signal: AbortSignal) => {
  const reader = request.body?.getReader()
  if (!reader) return null
  const cancel = () => {
    void reader.cancel().catch(() => undefined)
  }
  signal.addEventListener('abort', cancel, { once: true })
  const parts: Uint8Array[] = []
  let total = 0
  try {
    while (true) {
      const chunk = await reader.read()
      if (chunk.done) break
      total += chunk.value.byteLength
      if (total > packageLimits.compressed) {
        await reader.cancel()
        return null
      }
      parts.push(chunk.value)
    }
    return Buffer.concat(parts, total)
  } finally {
    signal.removeEventListener('abort', cancel)
    reader.releaseLock()
  }
}

/** 校验社区引用和来源键，取得授权后保存并登记原生 ZIP。 */
export const uploadArchive = async (
  request: Request,
  backendToken: string,
  bucket: R2Bucket,
  secret: string,
  trace = new ArchiveTrace(),
): Promise<Response> => {
  trace.begin('authorize')
  const params = new URL(request.url).searchParams
  const communityRef = params.get('communityRef')
  const sourceKey = params.get('sourceKey')
  if (
    params.size !== 2 ||
    !communityRef ||
    !/^cm_[0-9a-f]{32}$/.test(communityRef) ||
    !sourceKey ||
    !/^[A-Za-z0-9_.-]{1,128}$/.test(sourceKey) ||
    request.headers.get('content-type') !== 'application/zip' ||
    !request.body
  ) {
    trace.record('invalid_input', 400)
    return rejected(400)
  }
  if (Number(request.headers.get('content-length')) > packageLimits.compressed) {
    trace.record('limit', 413)
    return rejected(413)
  }
  if (!secret?.trim()) {
    trace.record('unavailable', 503)
    return rejected(503, 'import_dispatch_unavailable')
  }
  try {
    const auth = (await postImport(
      'archive/authorize',
      { communityRef, sourceKey },
      backendToken,
      trace,
    )) as {
      communityId: number
      actorId: number
      sourceKey: string
    }
    if (
      !Number.isSafeInteger(auth.communityId) ||
      auth.communityId < 1 ||
      auth.sourceKey !== sourceKey ||
      !Number.isSafeInteger(auth.actorId) ||
      auth.actorId < 1
    ) {
      trace.record('invalid_response', 403)
      return rejected(403, 'import_forbidden')
    }
    trace.record('complete')
    trace.begin('read_validate')
    const bytes = await bounded((signal) => readZip(request, signal))
    if (!bytes) {
      trace.record('limit', 413)
      return rejected(413)
    }
    if (!bytes.length || decodeNativeZip(bytes).manifest.sourceKey !== sourceKey) {
      trace.record('invalid_input', 400)
      return rejected(400)
    }
    const artifactRef = `import/uploads/${randomUUID()}.zip`
    const digest = sha256(bytes)
    const expiresAt = new Date(Math.floor(Date.now() / 1000) * 1000 + 3_600_000).toISOString()
    const proof = createHmac('sha256', secret)
      .update(
        JSON.stringify([
          'archive',
          auth.communityId,
          auth.actorId,
          sourceKey,
          artifactRef,
          digest,
          expiresAt,
        ]),
      )
      .digest('hex')
    trace.record('complete')
    trace.begin('r2')
    const uploaded = await bounded(() =>
      bucket.put(artifactRef, bytes, {
        onlyIf: { etagDoesNotMatch: '*' },
        customMetadata: { expiresAt },
      }),
    )
    if (!uploaded) {
      trace.record('storage_error', 503)
      return rejected(503, 'import_dispatch_unavailable')
    }
    trace.record('complete')
    trace.begin('register')
    const registered = (await postImport(
      'archive',
      {
        communityId: auth.communityId,
        actorId: auth.actorId,
        sourceKey,
        artifactRef,
        digest,
        expiresAt,
        proof,
      },
      undefined,
      trace,
    )) as { artifactRef: string; sourceKey: string; expiresAt: string }
    if (
      registered.artifactRef !== artifactRef ||
      registered.sourceKey !== sourceKey ||
      Date.parse(registered.expiresAt) !== Date.parse(expiresAt)
    ) {
      trace.record('invalid_response', 503)
      return rejected(503, 'import_dispatch_unavailable')
    }
    trace.record('complete', 200)
    return jsonResponse({ source: { platform: 'archive', sourceKey, artifactRef }, expiresAt }, 200)
  } catch (error) {
    if (error instanceof NativePackageError) {
      const status = error.stage === 'limit' ? 413 : 400
      trace.record(status === 413 ? 'limit' : 'invalid_input', status)
      return rejected(status)
    }
    if (error instanceof CallbackError && !error.retryable) {
      const status =
        error.code === 'import_forbidden'
          ? 403
          : error.code === 'import_service_principal_invalid'
            ? 401
            : 400
      trace.record('service_error', status)
      return rejected(status, error.code)
    }
    trace.record(
      isTimeout(error)
        ? 'timeout'
        : error instanceof CallbackError
          ? 'service_error'
          : 'unavailable',
      503,
    )
    return rejected(503, 'import_dispatch_unavailable')
  }
}

/** 仅返回指定分析实例的清单或清单声明且摘要匹配的文件。 */
export const packageFile = async (request: Request, bucket: R2Bucket): Promise<Response> => {
  const input = (await request.json().catch(() => null)) as Record<string, unknown> | null
  if (!input || typeof input.path !== 'string') return rejected(400)
  const { path, instanceId, ...fields } = input
  const key = decodeDispatch(fields)
  if (!key || key.phase !== 'analyze' || workflowInstanceId(key) !== instanceId)
    return rejected(400)
  try {
    checkPath(path, 'path')
    const root = `import/previews/${instanceId}/dataset/package/`
    const manifest = await bucket.get(root + 'manifest.json')
    if (!manifest || manifest.size > packageLimits.file)
      return rejected(404, 'import_job_not_found')
    const raw = new Uint8Array(await manifest.arrayBuffer())
    const decoded = decodeManifest(parsePackageJson(raw, 'manifest.json'))
    const headers = { 'Content-Type': 'application/octet-stream', 'Cache-Control': 'no-store' }
    if (path === 'manifest.json') return new Response(raw, { headers })
    const reference = [...decoded.contents, ...decoded.assets].find((item) => item.path === path)
    if (!reference) return rejected(404, 'import_job_not_found')
    const file = await bucket.get(root + path)
    if (!file || file.size > packageLimits.file) return rejected(404, 'import_job_not_found')
    const bytes = new Uint8Array(await file.arrayBuffer())
    if (sha256(bytes) !== reference.digest) return rejected(409, 'import_intent_conflict')
    return new Response(bytes, { headers })
  } catch (error) {
    if (error instanceof NativePackageError) return rejected(400)
    return rejected(503, 'import_dispatch_unavailable')
  }
}
