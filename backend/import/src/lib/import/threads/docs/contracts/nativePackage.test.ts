import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { crc32, deflateRawSync, deflateSync } from 'node:zlib'

import { describe, expect, it } from 'vitest'

import { rebuildReferences } from '../rebuildReferences'
import {
  decodeNativePackage,
  decodeNativeZip,
  NativePackageError,
  packageLimits,
} from './nativePackage'

const root = resolve(process.cwd(), '../../docs/import/m3-0/a')
const json = (value: unknown) => Buffer.from(JSON.stringify(value))
const digest = (bytes: Uint8Array) => createHash('sha256').update(bytes).digest('hex')
const read = (path: string) => readFileSync(resolve(root, path))
const load = (name = 'B') => {
  const manifest = JSON.parse(read(name + '/manifest.json').toString())
  const files = new Map<string, Uint8Array>()
  for (const { path } of [...manifest.contents, ...manifest.assets])
    files.set(path, read(name + '/' + path))
  files.set('manifest.json', json(manifest))
  return { manifest, files }
}

const changeBody = (pkg: ReturnType<typeof load>, key: string, change: (body: any) => void) => {
  const item = pkg.manifest.contents.find(
    (entry: { contentKey: string }) => entry.contentKey === key,
  )
  const data = JSON.parse(Buffer.from(pkg.files.get(item.path)!).toString())
  change(data)
  const bytes = json(data)
  pkg.files.set(item.path, bytes)
  item.digest = digest(bytes)
  pkg.files.set('manifest.json', json(pkg.manifest))
}

type TCase = { stage: string; reason: string; path: string; value: unknown; body?: string }
const cases: TCase[] = JSON.parse(read('C.json').toString())
const rejected = (run: () => unknown, stage: string, reason: string) => {
  try {
    run()
  } catch (error) {
    expect(error).toBeInstanceOf(NativePackageError)
    expect(error).toMatchObject({ stage, reason })
    return
  }
  throw new Error('Expected rejection: ' + reason)
}

describe('原生包 v2', () => {
  it.each([
    ['a'.repeat(128), true],
    ['a'.repeat(129), true],
    ['a'.repeat(255), true],
    ['a'.repeat(256), false],
    ['文'.repeat(85), true],
    ['文'.repeat(85) + 'a', false],
  ] as const)('按 UTF-8 字节数核对来源集合键 %#', (key, valid) => {
    const pkg = load('A')
    pkg.manifest.collections[0].sourceCollectionKey = key
    pkg.files.set('manifest.json', json(pkg.manifest))
    if (valid) {
      expect(decodeNativePackage(pkg.files).manifest.collections[0].sourceCollectionKey).toBe(key)
    } else {
      rejected(() => decodeNativePackage(pkg.files), 'limit', '字段过长')
    }
  })

  it.each(['A', 'B'])(
    '读取 %s 原始文件，保留完整导航与正文，允许已校验 PNG 进入授权流程',
    (name) => {
      const pkg = load(name)
      const result = decodeNativePackage(pkg.files)
      expect(result.manifest).toEqual(pkg.manifest)
      expect(result.bodies.size).toBe(pkg.manifest.contents.length)
      expect(result.bodies.get('setup')).toEqual(
        JSON.parse(read(name + '/content/setup.json').toString()),
      )
      expect(result.blockers).toEqual([])
    },
  )

  it.each([
    'jpeg',
    'badCRC',
    'badDeflate',
    'badFilter',
    'interlaced',
    'palette',
    'tooLarge',
    'truncated',
  ])('保留不支持或损坏的图片阻断 %s', (fault) => {
    const pkg = load()
    const asset = pkg.manifest.assets[0]
    let bytes = Buffer.from(pkg.files.get(asset.path)!)
    if (fault === 'jpeg') bytes = Buffer.from([255, 216, 255, 217])
    if (fault === 'truncated') bytes = bytes.subarray(0, 45)
    if (fault === 'badCRC') bytes[30] ^= 1
    if (fault === 'interlaced') bytes[28] = 1
    if (fault === 'palette') bytes[25] = 3
    if (fault === 'tooLarge') bytes.writeUInt32BE(8_000_001, 16)
    if (['interlaced', 'palette', 'tooLarge'].includes(fault))
      bytes.writeUInt32BE(crc32(bytes.subarray(12, 29)), 29)
    if (fault === 'badDeflate' || fault === 'badFilter') {
      const data = fault === 'badFilter' ? deflateSync(Buffer.from([5, 0, 0])) : Buffer.from([0, 1])
      const chunk = Buffer.concat([Buffer.from('IDAT'), data])
      const frame = Buffer.alloc(8)
      frame.writeUInt32BE(data.length)
      frame.writeUInt32BE(crc32(chunk), 4)
      bytes = Buffer.concat([
        bytes.subarray(0, 33),
        frame.subarray(0, 4),
        chunk,
        frame.subarray(4),
        bytes.subarray(-12),
      ])
    }
    asset.digest = digest(bytes)
    pkg.files.set(asset.path, bytes)
    pkg.files.set('manifest.json', json(pkg.manifest))
    expect(decodeNativePackage(pkg.files).blockers).toEqual([
      { reason: '不支持或损坏的图片资源', path: 'content/setup.json.1' },
    ])
  })

  it('拒绝嵌套图片和夹带额外属性的空文本', () => {
    for (const nested of [true, false]) {
      const pkg = load()
      changeBody(pkg, 'setup', (body) => {
        if (nested) body[0].children.push(body.pop())
        else body[1].children[0].bold = true
      })
      rejected(() => decodeNativePackage(pkg.files), 'semantic', '图片节点无效')
    }
  })

  it.each(['navigation', 'body'])(
    'identifies nested anchor at the offending field in %s',
    (location) => {
      const pkg = load()
      if (location === 'navigation') {
        pkg.manifest.collections[0].tabs[0].groups[0].pages[2].target.anchor = 'setup'
        pkg.files.set('manifest.json', json(pkg.manifest))
      } else {
        changeBody(pkg, 'desktop-intro', (body) => {
          body[0].children[1].target.anchor = 'intro'
        })
      }
      const path =
        location === 'navigation'
          ? 'collections.0.tabs.0.groups.0.pages.2.target.anchor'
          : 'content/desktop-intro.json.0.children.1.target.anchor'
      expect(() => decodeNativePackage(pkg.files)).toThrow(expect.objectContaining({ path }))
    },
  )

  it.each(['contentKey', 'assetKey', 'sourceCollectionKey', 'nodeKey'])(
    'rejects overlong UTF-8 %s before upload',
    (field) => {
      const pkg = load()
      const owner = {
        contentKey: pkg.manifest.contents[0],
        assetKey: pkg.manifest.assets[0],
        sourceCollectionKey: pkg.manifest.collections[0],
        nodeKey: pkg.manifest.collections[0].tabs[0],
      }[field]!
      owner[field] = '文'.repeat(86)
      pkg.files.set('manifest.json', json(pkg.manifest))
      expect(() => decodeNativePackage(pkg.files)).toThrow(
        expect.objectContaining({
          stage: 'limit',
          path: expect.stringMatching(new RegExp('\\.' + field + '$')),
        }),
      )
    },
  )

  it.each(cases)('$stage $reason $path', ({ path, value, body, reason, stage }) => {
    const pkg = load()
    const mutate = (data: any) => {
      const parts = path.split('.')
      const field = parts.pop()!
      const parent = parts.reduce((object, key) => object[key], data)
      if (value === null) delete parent[field]
      else parent[field] = value
    }
    if (body) changeBody(pkg, body, mutate)
    else {
      mutate(pkg.manifest)
      pkg.files.set('manifest.json', json(pkg.manifest))
    }
    rejected(() => decodeNativePackage(pkg.files), stage, reason)
  })

  it('保留导航与正文的独立锚点，用授权节点地址重建正文', () => {
    const pkg = load()
    const nav = pkg.manifest.collections[0].tabs[0].groups[0].pages[2]
    nav.anchor = 'setup'
    changeBody(pkg, 'desktop-intro', (body) => {
      body[0].children[1].anchor = 'intro'
    })
    const decoded = decodeNativePackage(pkg.files)
    expect(decoded.manifest.collections[0].tabs[0].groups[0].pages[2]).toEqual(nav)
    const href = '/home/doc?collection=cloud&node=cloud-intro'
    const body = rebuildReferences(decoded.bodies.get('desktop-intro'), {
      links: [
        { sourceCollectionKey: 'cloud', nodeKey: 'intro', contentKey: 'cloud-intro', href },
        {
          sourceCollectionKey: 'cloud',
          nodeKey: 'setup',
          contentKey: 'setup',
          href: '/home/doc?collection=cloud&node=setup',
        },
      ],
      assets: {},
    })
    expect(body[0]).toMatchObject({
      children: [
        { text: '快速开始' },
        { url: href + '#intro' },
        { url: '/home/doc?collection=cloud&node=setup' },
      ],
    })
  })

  it('真实 Plate 外部链接与三键内部链接都可解析', () => {
    const pkg = load()
    changeBody(pkg, 'desktop-intro', (body) => {
      body[0].children[1].target.contentKey = 'cloud-intro'
      body[0].children[2] = {
        type: 'a',
        url: 'https://example.org/docs',
        target: '_blank',
        children: [{ text: '外部链接' }],
      }
    })
    expect(decodeNativePackage(pkg.files).bodies.get('desktop-intro')).toEqual(
      JSON.parse(Buffer.from(pkg.files.get('content/desktop-intro.json')!).toString()),
    )
  })

  it.each([
    'javascript:alert(1)',
    'data:text/html,x',
    '//example.org',
    'https://user:pass@example.org',
    'https://x.test/\\bad',
    'https://x.test/\n',
    'http:/example.org',
  ])('拒绝危险链接 %s', (url) => {
    const pkg = load()
    changeBody(pkg, 'desktop-intro', (body) => {
      body[0].children[1] = { type: 'a', url, children: [{ text: '外部链接' }] }
    })
    rejected(() => decodeNativePackage(pkg.files), 'semantic', '危险 URL')
  })

  it('拒绝原始清单和正文中转义后同名的键', () => {
    const pkg = load()
    pkg.files.set('manifest.json', Buffer.from('{"version":2,"vers\\u0069on":2}'))
    rejected(() => decodeNativePackage(pkg.files), 'archive', '重复 JSON 字段')
    const body = load()
    const bytes = Buffer.from('[{"type":"p","children":[{"text":"a","te\\u0078t":"b"}]}]')
    body.files.set('content/setup.json', bytes)
    body.manifest.contents[2].digest = digest(bytes)
    body.files.set('manifest.json', json(body.manifest))
    rejected(() => decodeNativePackage(body.files), 'archive', '重复 JSON 字段')
  })

  it('拒绝非法 UTF-8、危险对象键和未声明文件', () => {
    const pkg = load()
    pkg.files.set('manifest.json', Buffer.from([0xff]))
    rejected(() => decodeNativePackage(pkg.files), 'archive', '非法 UTF-8')
    pkg.files.set('manifest.json', Buffer.from('{"__proto__":{}}'))
    rejected(() => decodeNativePackage(pkg.files), 'archive', '危险 JSON 字段')
    pkg.files.set('manifest.json', json(pkg.manifest))
    pkg.files.set('extra', Buffer.alloc(0))
    rejected(() => decodeNativePackage(pkg.files), 'semantic', '未声明文件')
  })

  it('拒绝未知 Plate 节点、图片外部地址和混用链接', () => {
    const unknown = load()
    changeBody(unknown, 'setup', (body) => {
      body[0].type = 'unregistered'
    })
    rejected(() => decodeNativePackage(unknown.files), 'semantic', '正文结构无效')
    const image = load()
    changeBody(image, 'setup', (body) => {
      body[1].url = 'https://example.org/image.png'
    })
    rejected(() => decodeNativePackage(image.files), 'semantic', '图片节点无效')
    const mixed = load()
    changeBody(mixed, 'desktop-intro', (body) => {
      body[0].children[1].url = 'https://example.org'
    })
    rejected(() => decodeNativePackage(mixed.files), 'semantic', '正文链接目标无效')
  })

  it('拒绝错误的摘要编码和重复文件路径', () => {
    const pkg = load()
    pkg.manifest.contents[0].digest = pkg.manifest.contents[0].digest.toUpperCase()
    pkg.files.set('manifest.json', json(pkg.manifest))
    rejected(() => decodeNativePackage(pkg.files), 'semantic', '正文摘要不符')
    const repeated = load()
    repeated.manifest.assets[0].path = repeated.manifest.contents[0].path
    repeated.files.set('manifest.json', json(repeated.manifest))
    rejected(() => decodeNativePackage(repeated.files), 'semantic', '重复文件路径')
  })

  it('正文原始字节按包含边界的 2 MiB 限制，摘要包含空白', () => {
    const pkg = load()
    const bytes = Buffer.alloc(packageLimits.body, 32)
    bytes.set(pkg.files.get('content/setup.json')!)
    pkg.files.set('content/setup.json', bytes)
    pkg.manifest.contents[2].digest = digest(bytes)
    pkg.files.set('manifest.json', json(pkg.manifest))
    expect(decodeNativePackage(pkg.files).bodies.size).toBe(3)
    pkg.files.set('content/setup.json', Buffer.concat([bytes, Buffer.from(' ')]))
    rejected(() => decodeNativePackage(pkg.files), 'limit', '正文体积超限')
  })

  it('拒绝超深导航、超量节点和超量文件', () => {
    const pkg = load()
    const group = pkg.manifest.collections[0].tabs[0].groups[0]
    let pages = group.pages
    for (let i = 0; i < packageLimits.depth; i++)
      pages = [{ type: 'group', title: 'nested', nodeKey: 'g' + i, pages }]
    group.pages = pages
    pkg.files.set('manifest.json', json(pkg.manifest))
    rejected(() => decodeNativePackage(pkg.files), 'limit', '导航深度超限')
    group.pages = Array.from({ length: packageLimits.nodes }, (_, i) => ({
      type: 'group',
      title: 'nested',
      nodeKey: 'g' + i,
      pages: [],
    }))
    pkg.files.set('manifest.json', json(pkg.manifest))
    rejected(() => decodeNativePackage(pkg.files), 'limit', '导航节点超限')
    for (let i = 0; i < packageLimits.files; i++) pkg.files.set('extra' + i, Buffer.alloc(0))
    rejected(() => decodeNativePackage(pkg.files), 'limit', '文件数超限')
  })
})

const zip = (files: Iterable<[string, Uint8Array]>, method = 8, mode = 0o100644) => {
  const local: Buffer[] = []
  const directory: Buffer[] = []
  let position = 0
  for (const [path, bytes] of files) {
    const name = Buffer.from(path)
    const data = method === 8 ? deflateRawSync(bytes) : Buffer.from(bytes)
    const header = Buffer.alloc(30)
    header.writeUInt32LE(0x04034b50)
    header.writeUInt16LE(20, 4)
    header.writeUInt16LE(0x800, 6)
    header.writeUInt16LE(method, 8)
    header.writeUInt32LE(crc32(bytes), 14)
    header.writeUInt32LE(data.length, 18)
    header.writeUInt32LE(bytes.length, 22)
    header.writeUInt16LE(name.length, 26)
    const entry = Buffer.alloc(46)
    entry.writeUInt32LE(0x02014b50)
    entry.writeUInt16LE(0x0314, 4)
    header.copy(entry, 6, 4)
    entry.writeUInt32LE(mode * 65536, 38)
    entry.writeUInt32LE(position, 42)
    local.push(header, name, data)
    directory.push(entry, name)
    position += header.length + name.length + data.length
  }
  const central = Buffer.concat(directory)
  const end = Buffer.alloc(22)
  end.writeUInt32LE(0x06054b50)
  end.writeUInt16LE(directory.length / 2, 8)
  end.writeUInt16LE(directory.length / 2, 10)
  end.writeUInt32LE(central.length, 12)
  end.writeUInt32LE(position, 16)
  return Buffer.concat([...local, central, end])
}

describe('原生 ZIP', () => {
  it.each([0, 8])('读取标准 ZIP method %i', (method) => {
    const pkg = load()
    expect(decodeNativeZip(zip(pkg.files, method))).toEqual(decodeNativePackage(pkg.files))
  })
  it.each(['../manifest.json', 'C:/x', '/x', 'a/../b', 'a\\b', 'a//b', 'a\u0000b'])(
    '拒绝危险文件名 %s',
    (path) => {
      rejected(() => decodeNativeZip(zip([[path, Buffer.alloc(0)]])), 'archive', '归档路径')
    },
  )
  it('限制实际解压量，拒绝隐藏本地记录和加密标志', () => {
    const bytes = zip(load().files)
    const directory = bytes.readUInt32LE(bytes.length - 6)
    bytes.writeUInt32LE(1, 22)
    bytes.writeUInt32LE(1, directory + 24)
    rejected(() => decodeNativeZip(bytes), 'archive', 'ZIP 解压失败或超过声明大小')

    const encrypted = zip(load().files)
    encrypted.writeUInt16LE(0x801, encrypted.readUInt32LE(encrypted.length - 6) + 8)
    rejected(() => decodeNativeZip(encrypted), 'archive', 'ZIP 结构无效')

    const hidden = zip(load().files)
    const end = hidden.length - 22
    const first = hidden.readUInt32LE(end + 16)
    const next = first + 46 + hidden.readUInt16LE(first + 28)
    const truncated = Buffer.concat([hidden.subarray(0, first), hidden.subarray(next)])
    const footer = truncated.length - 22
    truncated.writeUInt16LE(hidden.readUInt16LE(end + 8) - 1, footer + 8)
    truncated.writeUInt16LE(hidden.readUInt16LE(end + 10) - 1, footer + 10)
    truncated.writeUInt32LE(footer - first, footer + 12)
    rejected(() => decodeNativeZip(truncated), 'archive', 'ZIP 结构无效')
  })

  it('拒绝符号链接、重复文件、伪造 CRC、超量声明及截断文件', () => {
    const files = load().files
    rejected(() => decodeNativeZip(zip(files, 0, 0o120777)), 'archive', '禁止符号链接')
    rejected(() => decodeNativeZip(zip([...files, ...files])), 'archive', '重复归档路径')
    const bytes = zip(files, 0)
    bytes[30 + bytes.readUInt16LE(26)] ^= 1
    rejected(() => decodeNativeZip(bytes), 'archive', 'ZIP 大小或 CRC 不符')
    const large = zip(files)
    large.writeUInt32LE(packageLimits.file + 1, large.readUInt32LE(large.length - 6) + 24)
    rejected(() => decodeNativeZip(large), 'limit', '单文件超限')
    rejected(() => decodeNativeZip(bytes.subarray(0, bytes.length - 1)), 'archive', 'ZIP 结构无效')
  })
})
