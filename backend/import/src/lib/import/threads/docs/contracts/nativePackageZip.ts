/**
 * 在解析清单前核对 ZIP 条目、路径和解压预算。
 * ZIP 字节 -> 归档检查 -> 文件路径与原始字节
 */
import { crc32, inflateRawSync } from 'node:zlib'

import { checkPath, decodeText, fail, packageLimits } from './nativePackageInput'

const invalid = (reason = 'ZIP 结构无效'): never => fail('archive', reason, 'zip')

const inflate = (data: Uint8Array, method: number, size: number) => {
  if (method === 0) return data
  try {
    return inflateRawSync(data, { maxOutputLength: Math.max(1, size) })
  } catch {
    return invalid('ZIP 解压失败或超过声明大小')
  }
}

/** 仅按已验证的中央目录访问普通文件，不使用归档路径创建磁盘文件。 */
export const readNativeZip = (archive: Uint8Array): Map<string, Uint8Array> => {
  if (archive.length > packageLimits.compressed) fail('limit', '压缩体积超限', 'zip')
  const view = new DataView(archive.buffer, archive.byteOffset, archive.byteLength)
  const u16 = (at: number) => view.getUint16(at, true)
  const u32 = (at: number) => view.getUint32(at, true)
  let end = archive.length - 22
  const min = Math.max(0, end - 65535)
  while (end >= min && (u32(end) !== 0x06054b50 || end + 22 + u16(end + 20) !== archive.length))
    end--
  if (end < min) return invalid()
  const count = u16(end + 10)
  const directory = u32(end + 16)
  if (u16(end + 4) || u16(end + 6) || u16(end + 8) !== count || directory + u32(end + 12) !== end)
    return invalid()
  if (count > packageLimits.files) fail('limit', '文件数超限', 'zip')

  const files = new Map<string, Uint8Array>()
  const paths = new Set<string>()
  const entries: {
    start: number
    finish: number
    data: Uint8Array
    path: string
    size: number
    crc: number
    method: number
    folder: boolean
  }[] = []
  let total = 0
  let offset = directory
  for (let i = 0; i < count; i++) {
    if (offset + 46 > end || u32(offset) !== 0x02014b50) return invalid()
    const flags = u16(offset + 8)
    const method = u16(offset + 10)
    const crc = u32(offset + 16)
    const compressed = u32(offset + 20)
    const size = u32(offset + 24)
    const nameLength = u16(offset + 28)
    const next = offset + 46 + nameLength + u16(offset + 30) + u16(offset + 32)
    const mode = u32(offset + 38) >>> 28
    const local = u32(offset + 42)
    if (next > end || u16(offset + 34) || flags & ~0x080e || ![0, 8].includes(method))
      return invalid()
    if (mode === 10) return invalid('禁止符号链接')
    if (![0, 4, 8].includes(mode)) return invalid('禁止特殊文件')
    const name = decodeText(archive.subarray(offset + 46, offset + 46 + nameLength), 'zip')
    const folder = name.endsWith('/')
    const path = folder ? name.slice(0, -1) : name
    checkPath(path, 'zip')
    if (paths.has(path)) return invalid('重复归档路径')
    paths.add(path)
    if ((mode === 4 && !folder) || (mode === 8 && folder) || (folder && size !== 0))
      return invalid()
    if (size > packageLimits.file) fail('limit', '单文件超限', path)
    total += size
    if (total > packageLimits.expanded) fail('limit', '展开体积超限', 'zip')
    if (
      local + 30 > directory ||
      u32(local) !== 0x04034b50 ||
      u16(local + 6) !== flags ||
      u16(local + 8) !== method ||
      u16(local + 26) !== nameLength
    )
      return invalid()
    const start = local + 30 + nameLength + u16(local + 28)
    const finish = start + compressed
    if (
      finish > directory ||
      decodeText(archive.subarray(local + 30, local + 30 + nameLength), 'zip') !== name
    )
      return invalid()
    let boundary = finish
    if (flags & 8) {
      if (finish + 12 > directory) return invalid()
      if (u32(finish) === 0x08074b50) boundary += 4
      if (
        boundary + 12 > directory ||
        u32(boundary) !== crc ||
        u32(boundary + 4) !== compressed ||
        u32(boundary + 8) !== size
      )
        return invalid()
      boundary += 12
    } else if (
      u32(local + 14) !== crc ||
      u32(local + 18) !== compressed ||
      u32(local + 22) !== size
    ) {
      return invalid()
    }
    entries.push({
      start: local,
      finish: boundary,
      data: archive.subarray(start, finish),
      path,
      size,
      crc,
      method,
      folder,
    })
    offset = next
  }
  if (offset !== end) return invalid()
  let cursor = 0
  for (const entry of entries.sort((left, right) => left.start - right.start)) {
    if (entry.start !== cursor) return invalid()
    cursor = entry.finish
  }
  if (cursor !== directory) return invalid()
  for (const { data, method, size, crc, folder, path } of entries) {
    const bytes = inflate(data, method, size)
    if (bytes.length !== size || crc32(bytes) !== crc) return invalid('ZIP 大小或 CRC 不符')
    if (!folder) files.set(path, bytes)
  }
  return files
}
