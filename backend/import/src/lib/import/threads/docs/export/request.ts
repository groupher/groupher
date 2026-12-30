/**
 * 限制导出请求体并校验有序的文件清单与损失报告。
 * 请求字节 -> JSON 和 Base64 校验 -> TExportInput
 */
import { checkPath, fail, packageLimits, parsePackageJson } from '../contracts/nativePackageInput'

export type TLoss = { code: string; count: number }
export type TExportInput = {
  format: 'native' | 'markdown'
  files: Map<string, Uint8Array>
  losses: TLoss[]
}

// 每个文件单独编码会增加填充。保留有限的文件名及 JSON 元数据空间。
export const maxRequestBytes = 140 * 1024 * 1024

const invalid = (): never => fail('schema', '导出请求无效', 'export')

const object = (input: unknown, fields: string[]) => {
  if (!input || typeof input !== 'object' || Array.isArray(input)) return invalid()
  const data = input as Record<string, unknown>
  if (
    Object.keys(data).length !== fields.length ||
    !fields.every((key) => Object.hasOwn(data, key))
  ) {
    return invalid()
  }
  return data
}

const safePath = (path: string) => {
  checkPath(path, 'files')
  if (path === 'manifest.json') return
  if (!/^(?:content|assets)\/[a-zA-Z0-9_.-]+(?:\/[a-zA-Z0-9_.-]+)*$/.test(path)) invalid()
  if (path.startsWith('content/') && !path.endsWith('.json')) invalid()
  if (path.startsWith('assets/') && !/\.(?:png|jpeg|jpg|webp|gif)$/i.test(path)) invalid()
}

const decodeFiles = (entries: unknown) => {
  if (!Array.isArray(entries) || !entries.length) return invalid()
  if (entries.length > packageLimits.files) fail('limit', '文件数超限', 'files')
  const files = new Map<string, Uint8Array>()
  let total = 0
  let previous = ''
  for (const entry of entries) {
    const { path, base64 } = object(entry, ['path', 'base64'])
    if (typeof path !== 'string' || typeof base64 !== 'string' || path <= previous) return invalid()
    safePath(path)
    previous = path
    if (base64.length > Math.ceil(packageLimits.file / 3) * 4) fail('limit', '单文件超限', 'files')
    if (!base64.length || base64.length % 4 !== 0 || /[^a-zA-Z0-9+/=]/.test(base64))
      return invalid()
    const size =
      (base64.length / 4) * 3 - (base64.endsWith('==') ? 2 : base64.endsWith('=') ? 1 : 0)
    total += size
    if (size > packageLimits.file || total > packageLimits.expanded)
      fail('limit', '展开体积超限', 'files')
    const bytes = Buffer.from(base64, 'base64')
    if (bytes.length !== size || bytes.toString('base64') !== base64) return invalid()
    files.set(path, bytes)
  }
  return files
}

/** 校验导出格式、损失项目和有序文件清单，将规范 Base64 解码为文件字节。 */
export function decodeRequest(input: unknown): TExportInput {
  const { format, files, losses } = object(input, ['format', 'files', 'losses'])
  if (format !== 'native' && format !== 'markdown') return invalid()
  if (!Array.isArray(losses) || losses.length > 128) return invalid()
  const codes = new Set<string>()
  const report = losses.map((item) => {
    const { code, count } = object(item, ['code', 'count'])
    if (
      typeof code !== 'string' ||
      !/^[a-z][a-z0-9_-]{0,79}$/.test(code) ||
      codes.has(code) ||
      typeof count !== 'number' ||
      !Number.isSafeInteger(count) ||
      count < 1
    )
      return invalid()
    codes.add(code)
    return { code, count }
  })
  return { format, files: decodeFiles(files), losses: report }
}

/** 按 140 MiB 上限读取请求流，核对声明长度并解析 JSON，字段校验交给 decodeRequest。 */
export async function readRequest(request: Request): Promise<unknown> {
  if (
    request.method !== 'POST' ||
    request.headers.get('content-type')?.split(';')[0].trim() !== 'application/json' ||
    new URL(request.url).search ||
    !request.body
  )
    return invalid()
  const size = request.headers.get('content-length')
  if (size && (!/^\d+$/.test(size) || Number(size) > maxRequestBytes)) {
    return fail('limit', '导出请求超限', 'export')
  }
  const reader = request.body.getReader()
  const chunks: Uint8Array[] = []
  let total = 0
  try {
    while (true) {
      const chunk = await reader.read()
      if (chunk.done) break
      total += chunk.value.byteLength
      if (total > maxRequestBytes) {
        await reader.cancel()
        return fail('limit', '导出请求超限', 'export')
      }
      chunks.push(chunk.value)
    }
  } finally {
    reader.releaseLock()
  }
  if (size && Number(size) !== total) return invalid()
  return parsePackageJson(Buffer.concat(chunks, total), 'export')
}
