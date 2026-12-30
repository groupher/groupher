import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'

import { describe, expect, it, vi } from 'vitest'

import { createApp } from '../../../../../app'
import {
  decodeNativePackage,
  decodeNativeZip,
  NativePackageError,
} from '../contracts/nativePackage'
import { readNativeZip } from '../contracts/nativePackageZip'
import { rebuildReferences } from '../rebuildReferences'
import { buildDocExport, handleDocExport } from './index'
import { maxRequestBytes } from './request'

const load = (name = 'B') => {
  const root = resolve(process.cwd(), '../../docs/import/m3-0/a', name)
  const manifest = JSON.parse(readFileSync(resolve(root, 'manifest.json'), 'utf8'))
  const paths = [
    'manifest.json',
    ...manifest.contents.map((x: { path: string }) => x.path),
    ...manifest.assets.map((x: { path: string }) => x.path),
  ]
  const files = paths
    .sort()
    .map((path) => ({ path, base64: readFileSync(resolve(root, path)).toString('base64') }))
  return { format: 'native', losses: [] as { code: string; count: number }[], files }
}

const request = (data: unknown) =>
  new Request('https://worker.test/internal/import/export', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify(data),
  })

const text = (data: Uint8Array | undefined) => Buffer.from(data!).toString()
const sha256 = (bytes: Uint8Array) => createHash('sha256').update(bytes).digest('hex')

describe('Docs 原生包导出', () => {
  it.each(['A', 'B'])('回环 %s 保留输入文件原始字节、内容摘要和集合顺序', (name) => {
    const input = load(name)
    const zip = buildDocExport(input)
    const files = readNativeZip(zip)
    const source = new Map(
      input.files.map(({ path, base64 }) => [path, Buffer.from(base64, 'base64')]),
    )
    expect([...files.keys()]).toEqual([...source.keys()])
    for (const [path, bytes] of files) expect(Buffer.from(bytes)).toEqual(source.get(path))
    const pkg = decodeNativeZip(zip)
    expect(pkg).toEqual(decodeNativePackage(source))
    expect(pkg.manifest.scope).toBe(name === 'A' ? 'public' : 'draft')
    expect(buildDocExport(input)).toEqual(zip)
  })

  it('在新目标上重建链接和原图引用，两个同名页独立，镜像正文只保存一份', () => {
    const pkg = decodeNativeZip(buildDocExport(load()))
    const [desktop, cloud] = pkg.manifest.collections
    const pages = desktop.tabs[0].groups[0].pages
    const cloudPages = cloud.tabs[0].groups[0].pages
    expect(pages[0]).toMatchObject({ nodeKey: 'intro', contentKey: 'desktop-intro' })
    expect(cloudPages[0]).toMatchObject({ nodeKey: 'intro', contentKey: 'cloud-intro' })
    expect(pages[1]).toMatchObject({ pages: [{ contentKey: 'setup', hidden: true }] })
    expect(cloudPages[1]).toMatchObject({ contentKey: 'setup', unlisted: true })
    expect(pkg.bodies.size).toBe(3)
    const references = {
      links: [
        {
          sourceCollectionKey: 'desktop',
          nodeKey: 'intro',
          contentKey: 'desktop-intro',
          href: '/new/doc?collection=desktop&node=page-3',
        },
        {
          sourceCollectionKey: 'cloud',
          nodeKey: 'intro',
          contentKey: 'cloud-intro',
          href: '/new/doc?collection=cloud&node=page-4',
        },
        {
          sourceCollectionKey: 'desktop',
          nodeKey: 'setup',
          contentKey: 'setup',
          href: '/new/doc?collection=desktop&node=page-5',
        },
      ],
      assets: { diagram: 'asset_new' },
    }
    expect(rebuildReferences(pkg.bodies.get('desktop-intro'), references)).toMatchObject([
      {
        children: [
          { text: '快速开始' },
          { url: '/new/doc?collection=cloud&node=page-4' },
          { url: '/new/doc?collection=desktop&node=page-5' },
        ],
      },
    ])
    expect(rebuildReferences(pkg.bodies.get('setup'), references)[1]).toMatchObject({
      type: 'img',
      assetPublicRef: 'asset_new',
    })
  })

  it('不接受额外身份字段、用户令牌或私有路径', () => {
    for (const input of [
      { ...load(), token: 'secret' },
      { ...load(), communityId: 'id' },
      { ...load(), files: [{ path: 'private/key', base64: 'YWJj' }] },
    ]) {
      expect(() => buildDocExport(input)).toThrow(NativePackageError)
    }
  })

  it.each([
    '../a',
    '/a',
    'content/../secret.json',
    'assets/a\\b.png',
    'assets/./a.png',
    'assets/%2e%2e/a.png',
    'assets/b.svg',
    'content/other.html',
    'assets/a.png\0',
  ])('阻止危险路径 %s', (path) => {
    expect(() => buildDocExport({ ...load(), files: [{ path, base64: 'YWJj' }] })).toThrow(
      NativePackageError,
    )
  })

  it('拒绝重复路径、顺序错误、非规范 Base64、错误摘要和多余文件', () => {
    const input = load()
    for (const files of [
      [...input.files, ...input.files],
      [...input.files].reverse(),
      [{ path: 'manifest.json', base64: 'YQ' }],
      [{ path: 'manifest.json', base64: 'YR==' }],
      [{ path: 'manifest.json', base64: 'YQ==\n' }],
      input.files.map((file) =>
        file.path === 'assets/setup.png' ? { ...file, base64: 'YWJj' } : file,
      ),
      [...input.files, { path: 'content/extra.json', base64: 'YWJj' }].sort((a, b) =>
        a.path < b.path ? -1 : 1,
      ),
    ])
      expect(() => buildDocExport({ ...input, files })).toThrow(NativePackageError)
  })
})

describe('Markdown ZIP', () => {
  it('正文链接在 Markdown 和清单中原样保留独立锚点', () => {
    const input = load()
    const manifestFile = input.files.find((file) => file.path === 'manifest.json')!
    const manifest = JSON.parse(Buffer.from(manifestFile.base64, 'base64').toString())
    const entry = manifest.contents[0]
    const bodyFile = input.files.find((file) => file.path === entry.path)!
    const body = JSON.parse(Buffer.from(bodyFile.base64, 'base64').toString())
    const [, page, content] = body[0].children
    page.anchor = 'part%20one'
    content.anchor = 'install%2Fcli'
    const bytes = Buffer.from(JSON.stringify(body))
    bodyFile.base64 = bytes.toString('base64')
    entry.digest = sha256(bytes)
    manifestFile.base64 = Buffer.from(JSON.stringify(manifest)).toString('base64')

    const files = readNativeZip(
      buildDocExport({
        ...input,
        format: 'markdown',
        losses: [{ code: 'markdown_fidelity', count: 3 }],
      }),
    )
    const markdown = text(files.get('content/page-1.md'))
    expect(markdown).toContain('[切换平台](page-2.md#part%20one)')
    expect(markdown).toContain('[安装](page-3.md#install%2Fcli)')
    const exported = JSON.parse(text(files.get('manifest.json')))
    expect(exported.contents[0].links).toEqual([
      { target: page.target, path: '0.children.1', anchor: page.anchor },
      { target: content.target, path: '0.children.2', anchor: content.anchor },
    ])
  })

  it('按正式位置重写双向和内容键链接，导出图片原件、导航与损失报告', () => {
    const input = {
      ...load(),
      format: 'markdown',
      losses: [{ code: 'markdown_fidelity', count: 3 }],
    }
    const files = readNativeZip(buildDocExport(input))
    const manifest = JSON.parse(text(files.get('manifest.json')))
    const original = decodeNativeZip(buildDocExport(load()))
    expect(manifest.collections).toEqual(original.manifest.collections)
    expect(manifest.contents).toHaveLength(3)
    expect(manifest.losses).toEqual(input.losses)
    expect(text(files.get('losses.md'))).toContain('markdown_fidelity × 3')
    expect(text(files.get('content/page-1.md'))).toContain('[切换平台](page-2.md)')
    expect(text(files.get('content/page-1.md'))).toContain('[安装](page-3.md)')
    expect(text(files.get('content/page-2.md'))).toContain('[切换平台](page-1.md)')
    expect(text(files.get('content/page-3.md'))).toContain('![image](../assets/setup.png)')
    expect(text(files.get('content/page-3.md'))).toContain('**备份**')
    expect(sha256(files.get('assets/setup.png')!)).toBe(manifest.assets[0].digest)
    expect(manifest.contents[0].links).toHaveLength(2)
    expect(manifest.contents[2].images).toEqual([{ assetKey: 'diagram', path: '1' }])
    for (const item of manifest.contents) expect(sha256(files.get(item.path)!)).toBe(item.digest)
    expect(files.has('content/desktop-intro.json')).toBe(false)
    expect(() => decodeNativePackage(files)).toThrow(NativePackageError)
  })

  it('无法确认损失或出现未声明引用时拒绝输出', () => {
    expect(() => buildDocExport({ ...load(), format: 'markdown' })).toThrow(NativePackageError)
    expect(() =>
      buildDocExport({ ...load(), format: 'markdown', losses: [{ code: 'x', count: 0 }] }),
    ).toThrow(NativePackageError)
  })
})

describe('内部服务响应', () => {
  it('只在完整包生成后交付，禁用缓存，不向外部取图', async () => {
    const fetch = vi.spyOn(globalThis, 'fetch')
    try {
      const response = await handleDocExport(request(load()))
      expect(response.status).toBe(200)
      expect(response.headers.get('content-type')).toBe('application/zip')
      expect(response.headers.get('cache-control')).toBe('private, no-store')
      expect(decodeNativeZip(new Uint8Array(await response.arrayBuffer())).manifest.version).toBe(2)
      expect(fetch).not.toHaveBeenCalled()
    } finally {
      fetch.mockRestore()
    }
  })

  it('拒绝超量请求、重复 JSON 属性和夹带用户授权信息，失败时无 ZIP 字节', async () => {
    const oversized = request(load())
    oversized.headers.set('content-length', String(maxRequestBytes + 1))
    const duplicate = new Request('https://worker.test/internal/import/export', {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: '{"format":"native","format":"markdown"}',
    })
    for (const [input, status] of [
      [oversized, 413],
      [duplicate, 400],
      [request({ ...load(), token: 'private' }), 400],
    ] as const) {
      const response = await handleDocExport(input)
      expect(response.status).toBe(status)
      expect(response.headers.get('cache-control')).toBe('private, no-store')
      expect(await response.json()).toEqual({ errorCode: 'import_input_invalid', retryable: false })
    }
  })
})

describe('Worker 服务鉴权边界', () => {
  it('过期凭据由服务验签层拒绝，不能进入打包或取得部分 ZIP', async () => {
    const encode = vi.fn(handleDocExport)
    const app = createApp({
      dispatchTokenVerifier: {
        verify: async (token, scope) => {
          if (token === 'expired') throw new Error('expired')
          return {
            audience: 'worker:import-api',
            subject: 'service:phoenix',
            scopes: new Set([scope]),
            tokenId: 'test',
          }
        },
      },
      handlers: { exportDocs: encode },
    })
    const post = (token: string) => {
      const input = request(load())
      input.headers.set('authorization', 'Bearer ' + token)
      return app.fetch(input)
    }
    const denied = await post('expired')
    expect(denied.status).toBe(401)
    expect(await denied.json()).toMatchObject({ errorCode: 'import_service_principal_invalid' })
    expect(encode).not.toHaveBeenCalled()
    const allowed = await post('current')
    expect(allowed.status).toBe(200)
    expect(decodeNativeZip(new Uint8Array(await allowed.arrayBuffer())).manifest.scope).toBe(
      'draft',
    )
    expect(encode).toHaveBeenCalledOnce()
  })
})
