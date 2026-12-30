/**
 * 处理已通过服务鉴权的 Docs 私有图片请求。
 *
 * Phoenix -> Assets Hub -> 私有目录或 R2
 */
import { validPng } from './doc-png'

export const docImageLimit = 10 * 1024 * 1024
const objectId = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
const headers = { 'cache-control': 'private, no-store', 'x-content-type-options': 'nosniff' }

export type DocImageStore = {
  get: (key: string) => Promise<Uint8Array | null>
  putIfAbsent: (key: string, bytes: Uint8Array) => Promise<boolean>
  discard: (key: string) => Promise<void>
}

/** 按请求方法选择服务权限。例如 GET 对应 assets:docs:get，未知方法返回 null。 */
export const docImageScope = (method: string) => {
  if (method === 'PUT') return 'assets:docs:put'
  if (method === 'GET') return 'assets:docs:get'
  if (method === 'DELETE') return 'assets:docs:delete'
  return null
}

const digest = async (bytes: Uint8Array) => {
  const hash = await crypto.subtle.digest('SHA-256', new Uint8Array(bytes))
  return Array.from(new Uint8Array(hash), (byte) => byte.toString(16).padStart(2, '0')).join('')
}

const boundedBody = async (request: Request) => {
  const reader = request.body?.getReader()
  if (!reader) return null
  const chunks: Uint8Array[] = []
  let length = 0
  while (true) {
    const { done, value } = await reader.read()
    if (done) break
    length += value.byteLength
    if (length > docImageLimit) {
      await reader.cancel()
      return null
    }
    chunks.push(value)
  }
  const bytes = new Uint8Array(length)
  let offset = 0
  for (const chunk of chunks) {
    bytes.set(chunk, offset)
    offset += chunk.byteLength
  }
  return bytes
}

/** 校验对象键、PNG 类型和摘要请求头。首次上传返回 201，重复上传相同内容返回 200，已删除的键拒绝重新写入。 */
export const handleDocImage = async (request: Request, key: string, store: DocImageStore) => {
  const failure = (status: number) => new Response(null, { headers, status })
  const expected = request.headers.get('x-content-sha256') || ''
  if (!objectId.test(key) || !/^[a-f0-9]{64}$/.test(expected)) return failure(400)
  if (request.headers.get('content-type') !== 'image/png') return failure(415)

  try {
    if (request.method === 'DELETE') {
      await store.discard(key)
      return failure(204)
    }
    if (request.method === 'GET') {
      const bytes = await store.get(key)
      if (!bytes || (await digest(bytes)) !== expected) return failure(404)
      return new Response(new Uint8Array(bytes), {
        headers: { ...headers, 'content-type': 'image/png' },
      })
    }
    if (request.method !== 'PUT') return failure(405)
    const bytes = await boundedBody(request)
    if (!bytes) return failure(413)
    if ((await digest(bytes)) !== expected || !(await validPng(bytes))) return failure(422)
    if (await store.putIfAbsent(key, bytes)) return failure(201)
    const previous = await store.get(key)
    return failure(previous && (await digest(previous)) === expected ? 200 : 409)
  } catch {
    return failure(503)
  }
}
