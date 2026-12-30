/**
 * 将已准备好的导出文件打包供下载。
 * 文件路径与字节 -> ZIP 编码 -> 归档字节
 */
import { crc32, deflateRawSync } from 'node:zlib'

import { checkPath, fail, packageLimits } from '../contracts/nativePackageInput'

/** 固定目录顺序、UTF-8 文件名和 DOS 日期。只写普通文件，不携带主机元数据。 */
export function zipFiles(files: ReadonlyMap<string, Uint8Array>): Uint8Array<ArrayBuffer> {
  if (files.size > packageLimits.files) fail('limit', '文件数超限', 'files')
  const local: Buffer[] = []
  const central: Buffer[] = []
  let offset = 0
  let directorySize = 0
  let expanded = 0
  for (const path of [...files.keys()].sort()) {
    checkPath(path, 'files')
    const bytes = files.get(path)!
    expanded += bytes.length
    if (bytes.length > packageLimits.file || expanded > packageLimits.expanded) {
      fail('limit', '展开体积超限', 'files')
    }
    const name = Buffer.from(path, 'utf8')
    const compressed = deflateRawSync(bytes)
    const method = compressed.length < bytes.length ? 8 : 0
    const data = method === 8 ? compressed : Buffer.from(bytes)
    const header = Buffer.alloc(30)
    header.writeUInt32LE(0x04034b50)
    header.writeUInt16LE(20, 4)
    header.writeUInt16LE(0x0800, 6)
    header.writeUInt16LE(method, 8)
    header.writeUInt16LE(0x21, 12)
    header.writeUInt32LE(crc32(bytes), 14)
    header.writeUInt32LE(data.length, 18)
    header.writeUInt32LE(bytes.length, 22)
    header.writeUInt16LE(name.length, 26)

    const entry = Buffer.alloc(46)
    entry.writeUInt32LE(0x02014b50)
    entry.writeUInt16LE(0x0314, 4)
    header.copy(entry, 6, 4)
    entry.writeUInt32LE(0o100644 * 65536, 38)
    entry.writeUInt32LE(offset, 42)
    offset += header.length + name.length + data.length
    directorySize += entry.length + name.length
    if (offset + directorySize + 22 > packageLimits.compressed) {
      fail('limit', '压缩体积超限', 'zip')
    }
    local.push(header, name, data)
    central.push(entry, name)
  }

  const end = Buffer.alloc(22)
  end.writeUInt32LE(0x06054b50)
  end.writeUInt16LE(files.size, 8)
  end.writeUInt16LE(files.size, 10)
  end.writeUInt32LE(directorySize, 12)
  end.writeUInt32LE(offset, 16)
  return Buffer.concat([...local, ...central, end], offset + directorySize + end.length)
}
