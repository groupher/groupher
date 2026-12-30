/**
 * 校验非隔行、每通道 8 位的 PNG，保留原始字节。
 *
 * 图片上传 -> PNG 数据块校验 -> 解压检查扫描行
 */
const signature = [137, 80, 78, 71, 13, 10, 26, 10]
const channels = new Map([
  [0, 1],
  [2, 3],
  [4, 2],
  [6, 4],
])
const maxPixels = 8_000_000
const ancillary = new Set(['sRGB', 'gAMA', 'pHYs', 'cHRM'])

const crcTable = Uint32Array.from({ length: 256 }, (_, index) => {
  let crc = index
  for (let bit = 0; bit < 8; bit++) crc = (crc >>> 1) ^ (crc & 1 ? 0xedb88320 : 0)
  return crc
})

const crc = (bytes: Uint8Array) => {
  let value = 0xffffffff
  for (const byte of bytes) value = (value >>> 8) ^ crcTable[(value ^ byte) & 255]!
  return (value ^ 0xffffffff) >>> 0
}

const scanlines = async (blocks: Uint8Array[], stride: number, height: number) => {
  const stream = new Blob(blocks.map((block) => new Uint8Array(block))).stream()
  const reader = stream.pipeThrough(new DecompressionStream('deflate')).getReader()
  let total = 0
  try {
    while (true) {
      const { value, done } = await reader.read()
      if (done) return total === stride * height
      if (total + value.length > stride * height) return false
      for (
        let index = (stride - (total % stride)) % stride;
        index < value.length;
        index += stride
      ) {
        if (value[index]! > 4) return false
      }
      total += value.length
    }
  } catch {
    return false
  } finally {
    await reader.cancel().catch(() => undefined)
  }
}

/** 检查 PNG 签名、数据块校验和、像素上限及解压后的扫描行长度和滤波类型。 */
export const validPng = async (bytes: Uint8Array) => {
  if (!signature.every((byte, index) => bytes[index] === byte)) return false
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
    if (crc(bytes.subarray(offset + 4, end)) !== view.getUint32(end)) return false
    const data = bytes.subarray(offset + 8, end)

    if (offset === signature.length) {
      if (type !== 'IHDR' || size !== 13) return false
      const width = view.getUint32(offset + 8)
      height = view.getUint32(offset + 12)
      const count = channels.get(data[9]!)
      if (!width || !height || width * height > maxPixels || !count) return false
      if (data[8] !== 8 || data[10] || data[11] || data[12]) return false
      stride = width * count + 1
    } else if (type === 'IDAT') {
      blocks.push(data)
    } else if (type === 'IEND') {
      if (size !== 0 || end + 4 !== bytes.length || blocks.length === 0) return false
      return scanlines(blocks, stride, height)
    } else if (!ancillary.has(type) || blocks.length) {
      return false
    }
    offset = end + 4
  }
  return false
}
