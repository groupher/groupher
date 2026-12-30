/**
 * 原生包和 GitHub 图片共用的 PNG 检查，限制尺寸和解压结果。
 * 图片字节 -> PNG 块和像素数据检查 -> 支持判定
 */
import { crc32, inflateSync } from 'node:zlib'

// 同步预检与 Assets Hub 的 doc-png.ts 对齐。Hub 在实际写入前仍独立校验原图。
const signature = [137, 80, 78, 71, 13, 10, 26, 10]
const channels = new Map([
  [0, 1],
  [2, 3],
  [4, 2],
  [6, 4],
])
const ancillary = new Set(['sRGB', 'gAMA', 'pHYs', 'cHRM'])

const validScanlines = (blocks: Uint8Array[], stride: number, height: number) => {
  try {
    const compressed = Buffer.concat(blocks)
    const size = stride * height
    // Node 的 info 选项返回解压结果和输入消耗量，类型声明仅描述默认返回值。
    const { buffer, engine } = inflateSync(compressed, {
      maxOutputLength: size,
      info: true,
    }) as unknown as {
      buffer: Uint8Array
      engine: { bytesWritten: number }
    }
    if (buffer.length !== size || engine.bytesWritten !== compressed.length) return false
    for (let i = 0; i < size; i += stride) {
      if (buffer[i] > 4) return false
    }
    return true
  } catch {
    return false
  }
}

/** 验证 PNG 的块结构、编码和解压数据，超过 10 MiB 或 800 万像素时返回 false。 */
export const supportedPng = (bytes: Uint8Array): boolean => {
  if (bytes.length > 10 * 1024 * 1024 || !signature.every((byte, i) => bytes[i] === byte))
    return false
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)
  const blocks: Uint8Array[] = []
  let offset = signature.length
  let stride = 0
  let height = 0
  while (offset + 12 <= bytes.length) {
    const size = view.getUint32(offset)
    const end = offset + 8 + size
    if (end + 4 > bytes.length || blocks.length > 4096) return false
    const type = String.fromCharCode(...bytes.subarray(offset + 4, offset + 8))
    if (crc32(bytes.subarray(offset + 4, end)) !== view.getUint32(end)) return false
    const data = bytes.subarray(offset + 8, end)
    if (offset === signature.length) {
      if (type !== 'IHDR' || size !== 13) return false
      const width = view.getUint32(offset + 8)
      height = view.getUint32(offset + 12)
      const count = channels.get(data[9])
      if (!width || !height || width * height > 8_000_000 || !count) return false
      if (data[8] !== 8 || data[10] || data[11] || data[12]) return false
      stride = width * count + 1
    } else if (type === 'IDAT') {
      blocks.push(data)
    } else if (type === 'IEND') {
      return (
        size === 0 &&
        end + 4 === bytes.length &&
        blocks.length > 0 &&
        validScanlines(blocks, stride, height)
      )
    } else if (!ancillary.has(type) || blocks.length) {
      return false
    }
    offset = end + 4
  }
  return false
}
