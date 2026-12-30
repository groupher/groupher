/**
 * 为 Phoenix 的差异预览读取对应分析实例的正文。
 *
 * 正文定位 -> R2 清单与正文核验 -> 有界文本
 */
import type { R2Bucket } from '@cloudflare/workers-types'
import { extractPlainText } from '@groupher/rich-editor/node'
import { jsonResponse } from '@groupher/service/http'

import { bounded } from './archiveDiagnostics'
import { sha256 } from './core/preview-store/previewStore'
import {
  parsePackageJson,
  NativePackageError,
  packageLimits,
} from './threads/docs/contracts/nativePackageInput'
import { normalizedDigest, type Dataset } from './threads/docs/dataset'

const maxTextBytes = 64 * 1024
const digest = (value: unknown) => typeof value === 'string' && /^[0-9a-f]{64}$/.test(value)
const reject = (status: number, errorCode: string) =>
  jsonResponse({ errorCode, retryable: status === 503 }, status)
const invalid = () => reject(400, 'import_input_invalid')
const mismatch = () => reject(409, 'import_proof_invalid')
const expired = () => reject(409, 'import_attempt_stale')
const missing = () => reject(404, 'import_job_not_found')

const readInput = async (request: Request, signal: AbortSignal) => {
  if (
    new URL(request.url).search ||
    request.headers.get('content-type')?.split(';')[0] !== 'application/json' ||
    !request.body ||
    Number(request.headers.get('content-length')) > 4096
  )
    return null
  const reader = request.body.getReader()
  const cancel = () => {
    void reader.cancel().catch(() => undefined)
  }
  signal.addEventListener('abort', cancel, { once: true })
  const chunks: Uint8Array[] = []
  let size = 0
  try {
    while (true) {
      const { done, value } = await reader.read()
      if (done) break
      size += value.length
      if (size > 4096) {
        cancel()
        return null
      }
      chunks.push(value)
    }
    return parsePackageJson(Buffer.concat(chunks), 'request') as Record<string, unknown>
  } finally {
    signal.removeEventListener('abort', cancel)
    reader.releaseLock()
  }
}

const plainText = (nodes: unknown[]) => {
  const parts: string[] = []
  let blocks: unknown[] = []
  const flush = () => {
    if (blocks.length) parts.push(extractPlainText(blocks))
    blocks = []
  }
  for (const node of nodes) {
    if (node && typeof node === 'object' && 'type' in node && node.type === 'img') {
      flush()
      parts.push('[图片]')
    } else blocks.push(node)
  }
  flush()
  const bytes = Buffer.from(parts.join('\n'))
  const truncated = bytes.length > maxTextBytes
  let end = Math.min(bytes.length, maxTextBytes)
  while (end < bytes.length && (bytes[end] & 0xc0) === 0x80) end--
  return { text: bytes.subarray(0, end).toString('utf8'), truncated }
}

/** Phoenix 负责用户、冻结版本和映射授权。Worker 只读取指定分析实例的已验证正文。 */
export const differenceBody = async (request: Request, bucket: R2Bucket): Promise<Response> => {
  try {
    const input = await bounded((signal) => readInput(request, signal))
    if (
      !input ||
      typeof input !== 'object' ||
      Array.isArray(input) ||
      Object.keys(input).length !== 5
    )
      return invalid()
    const { instanceId, datasetDigest, contentKey, normalizedContentDigest, expiresAt } = input
    if (
      typeof instanceId !== 'string' ||
      !/^import-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}-analyze-[1-9][0-9]*$/.test(
        instanceId,
      ) ||
      !digest(datasetDigest) ||
      !digest(normalizedContentDigest) ||
      typeof contentKey !== 'string' ||
      !contentKey ||
      contentKey.includes('\0') ||
      Buffer.byteLength(contentKey) > 255 ||
      typeof expiresAt !== 'string' ||
      !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{3})?Z$/.test(expiresAt)
    )
      return invalid()
    const deadline = Date.parse(expiresAt)
    if (
      !Number.isFinite(deadline) ||
      new Date(deadline).toISOString() !==
        expiresAt.replace(/Z$/, expiresAt.includes('.') ? 'Z' : '.000Z')
    )
      return invalid()
    if (deadline <= Date.now()) return expired()
    const root = 'import/previews/' + instanceId + '/dataset/'
    const manifest = await bounded(() => bucket.get(root + 'manifest.json'))
    if (!manifest) return missing()
    if (manifest.size > 2 * 1024 * 1024) return mismatch()
    const bytes = new Uint8Array(await bounded(() => manifest.arrayBuffer()))
    if (bytes.length !== manifest.size || sha256(bytes) !== datasetDigest) return mismatch()
    const dataset = parsePackageJson(bytes, 'manifest') as Dataset
    if (
      dataset?.schemaVersion !== 2 ||
      dataset.codecVersion !== 'plate-v1' ||
      !Array.isArray(dataset.contents)
    )
      return mismatch()
    const entries = dataset.contents.filter((item) => item?.contentKey === contentKey)
    if (entries.length !== 1) return mismatch()
    const item = entries[0]
    const ref = 'bodies/' + sha256(contentKey) + '.json'
    if (
      item.bodyRef !== ref ||
      item.normalizedContentDigest !== normalizedContentDigest ||
      !Array.isArray(item.assetKeys)
    )
      return mismatch()
    if (deadline <= Date.now()) return expired()
    const file = await bounded(() => bucket.get(root + ref))
    if (!file) return missing()
    if (file.size > packageLimits.body) return mismatch()
    const raw = new Uint8Array(await bounded(() => file.arrayBuffer()))
    if (raw.length !== file.size) return mismatch()
    const body = parsePackageJson(raw, 'body')
    if (
      !Array.isArray(body) ||
      normalizedDigest(body, item.assetKeys.length > 0) !== normalizedContentDigest
    )
      return mismatch()
    const result = plainText(body)
    if (deadline <= Date.now()) return expired()
    return jsonResponse(result, 200)
  } catch (error) {
    if (error instanceof NativePackageError)
      return error.path === 'request' ? invalid() : mismatch()
    return reject(503, 'import_dispatch_unavailable')
  }
}
