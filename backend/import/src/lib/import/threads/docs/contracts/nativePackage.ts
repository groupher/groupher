/**
 * 原生包 v2 -> 核验文件和导航身份 -> 解析正文引用。仅产出来源事实，不授权或写入。
 * @see docs/import/m3-0/a/contract.md
 */
import { createHash } from 'node:crypto'

import { ArtimentPublisherError, assertValidArtimentValue } from '@groupher/publisher'

import { validAnchor } from '../linkAnchor'
import { checkPath, fail, hasControl, packageLimits, parsePackageJson } from './nativePackageInput'
import { decodeManifest, type TManifest, type TTarget } from './nativePackageManifest'
import { supportedPng } from './nativePackagePng'
import { readNativeZip } from './nativePackageZip'

export { NativePackageError, packageLimits } from './nativePackageInput'

type TFiles = ReadonlyMap<string, Uint8Array>
type TPages = Map<string, Map<string, string>>

const indexPages = (manifest: TManifest) => {
  const pages: TPages = new Map()
  const contents = new Set(manifest.contents.map((item) => item.contentKey))
  const links: { target: TTarget; path: string }[] = []
  manifest.collections.forEach((collection, i) => {
    const path = 'collections.' + i
    if (pages.has(collection.sourceCollectionKey))
      fail('semantic', '重复集合键', path + '.sourceCollectionKey')
    const positions = new Map<string, string>()
    pages.set(collection.sourceCollectionKey, positions)
    const keys = new Set<string>()
    const used = new Set<string>()
    const visit = (node: { nodeKey: string }, field: string) => {
      if (keys.has(node.nodeKey)) fail('semantic', '重复节点键', field + '.nodeKey')
      keys.add(node.nodeKey)
    }
    type TGroup = TManifest['collections'][number]['tabs'][number]['groups'][number]
    const visitGroup = (group: TGroup, field: string) => {
      group.pages.forEach((entry, index) => {
        const location = field + '.pages.' + index
        visit(entry, location)
        if (entry.type === 'group') visitGroup(entry, location)
        if (entry.type === 'link') links.push({ target: entry.target, path: location + '.target' })
        if (entry.type === 'page') {
          if (!contents.has(entry.contentKey))
            fail('semantic', '缺失正文引用', location + '.contentKey')
          if (used.has(entry.contentKey)) fail('semantic', '重复正式位置', location + '.contentKey')
          used.add(entry.contentKey)
          positions.set(entry.nodeKey, entry.contentKey)
        }
      })
    }
    collection.tabs.forEach((tab, index) => {
      const field = path + '.tabs.' + index
      visit(tab, field)
      tab.groups.forEach((group, index) => {
        const location = field + '.groups.' + index
        visit(group, location)
        visitGroup(group, location)
      })
    })
    const pins = new Set<string>()
    collection.pins.forEach(({ nodeKey }, index) => {
      const location = path + '.pins.' + index + '.nodeKey'
      if (!positions.has(nodeKey)) fail('semantic', '缺失 Pin 目标', location)
      if (pins.has(nodeKey)) fail('semantic', '重复 Pin 目标', location)
      pins.add(nodeKey)
    })
  })
  for (const { target, path } of links) {
    const content = pages.get(target.sourceCollectionKey)?.get(target.nodeKey)
    if (!content) fail('semantic', '缺失 Link 目标', path + '.nodeKey')
    if (content !== target.contentKey) fail('semantic', '目标与正文不一致', path + '.contentKey')
  }
  return pages
}

const checkLink = (target: unknown, path: string, pages: TPages, contents: Set<string>) => {
  const invalid = (field = path) => fail('semantic', '正文链接目标无效', field)
  if (!target || typeof target !== 'object' || Array.isArray(target)) return invalid()
  const { sourceCollectionKey, nodeKey, contentKey } = target as Partial<TTarget>
  const valid = (value: unknown): value is string =>
    typeof value === 'string' &&
    value.length > 0 &&
    Buffer.byteLength(value) <= 255 &&
    !value.includes('\0')
  const extra = Object.keys(target).find(
    (key) => !['sourceCollectionKey', 'nodeKey', 'contentKey'].includes(key),
  )
  if (extra !== undefined) return invalid(path + '.' + extra)
  if (sourceCollectionKey === undefined && nodeKey === undefined) {
    if (!valid(contentKey)) return invalid()
    if (!contents.has(contentKey)) fail('semantic', '缺失正文内容键链接', path + '.contentKey')
    return
  }
  if (
    !valid(sourceCollectionKey) ||
    !valid(nodeKey) ||
    (contentKey !== undefined && !valid(contentKey))
  )
    return invalid()
  const resolved = pages.get(sourceCollectionKey)?.get(nodeKey)
  if (!resolved) fail('semantic', '缺失跨集合正文链接', path + '.nodeKey')
  if (contentKey !== undefined && resolved !== contentKey)
    fail('semantic', '目标与正文不一致', path + '.contentKey')
}

const checkUrl = (value: unknown, path: string) => {
  if (
    typeof value !== 'string' ||
    !/^https?:\/\/[^/]/i.test(value) ||
    /[\s\\]/.test(value) ||
    hasControl(value)
  ) {
    return fail('semantic', '危险 URL', path)
  }
  if (value.length > 2048) fail('limit', 'URL 过长', path)
  const url = URL.canParse(value) ? new URL(value) : null
  if (!url || url.username || url.password || /^https?:\/\/[^/]*@/i.test(value))
    fail('semantic', '危险 URL', path)
}

const decodeBody = (
  bytes: Uint8Array,
  path: string,
  pages: TPages,
  contents: Set<string>,
  assets: Map<string, boolean>,
) => {
  const value = parsePackageJson(bytes, path)
  if (!Array.isArray(value) || !value.length) return fail('semantic', '正文结构无效', path)
  const blockers: { reason: string; path: string }[] = []
  try {
    assertValidArtimentValue(value)
  } catch (error) {
    if (!(error instanceof ArtimentPublisherError)) throw error
    if (error.code !== 'invalid_value') return fail('limit', error.code, path)
    // 原生 assetKey 在上传授权完成前不能直接传给 Publisher。仅允许独立图片块。
    if (
      !error.diagnostics?.length ||
      error.diagnostics.some((item) => item.code !== 'unknown_node' || item.nodeType !== 'img')
    ) {
      return fail('semantic', '正文结构无效', path)
    }
  }

  const visit = (node: Record<string, unknown>, field: string, depth: number) => {
    if (node.type === 'img') {
      if (typeof node.assetKey !== 'string' || !assets.has(node.assetKey))
        fail('semantic', '缺失图片引用', field + '.assetKey')
      if (
        depth !== 0 ||
        ['id', '_id'].some((key) => key in node && typeof node[key] !== 'string') ||
        Object.keys(node).some(
          (key) => !['assetKey', 'type', 'children', 'id', '_id'].includes(key),
        ) ||
        !Array.isArray(node.children) ||
        node.children.length !== 1 ||
        node.children[0]?.text !== '' ||
        Object.keys(node.children[0]).length !== 1
      ) {
        fail('semantic', '图片节点无效', field)
      }
      if (!assets.get(node.assetKey as string)) {
        blockers.push({ reason: '不支持或损坏的图片资源', path: field })
      }
    }
    if ('anchor' in node && (node.type !== 'a' || 'url' in node || !validAnchor(node.anchor)))
      fail('semantic', '链接锚点无效', field + '.anchor')
    if (node.type === 'a') {
      if ('url' in node) {
        if ('target' in node && node.target !== '_blank' && node.target !== '_self')
          fail('semantic', '正文链接目标无效', field + '.target')
        checkUrl(node.url, field + '.url')
      } else {
        checkLink(node.target, field + '.target', pages, contents)
      }
    } else if (
      'url' in node ||
      'src' in node ||
      'href' in node ||
      (node.icon !== null && typeof node.icon === 'object' && 'src' in node.icon)
    ) {
      fail('semantic', '危险 URL', field)
    }
    if (Array.isArray(node.children))
      node.children.forEach((child, i) => visit(child, field + '.children.' + i, depth + 1))
  }
  value.forEach((node, i) => visit(node, path + '.' + i, 0))
  return { value, blockers }
}

const checkFiles = (files: TFiles) => {
  if (files.size > packageLimits.files) fail('limit', '文件数超限', 'files')
  let total = 0
  for (const [path, bytes] of files) {
    checkPath(path, 'files')
    if (bytes.byteLength > packageLimits.file) fail('limit', '单文件超限', path)
    total += bytes.byteLength
    if (total > packageLimits.expanded) fail('limit', '展开体积超限', 'files')
  }
}

/** 输入按根目录路径索引，清单与正文必须保留原始字节。 */
export const decodeNativePackage = (files: TFiles) => {
  checkFiles(files)
  const root = files.get('manifest.json')
  if (!root) return fail('archive', '缺少清单', 'manifest.json')
  const manifest = decodeManifest(parsePackageJson(root, 'manifest.json'))
  const paths = new Set(['manifest.json'])
  const verify = (item: { path: string; digest: string }, field: string, fileType: string) => {
    if (paths.has(item.path)) fail('semantic', '重复文件路径', field + '.path')
    paths.add(item.path)
    const bytes = files.get(item.path)
    if (!bytes) return fail('semantic', '缺少' + fileType + '文件', field + '.path')
    if (fileType === '正文' && bytes.byteLength > packageLimits.body)
      fail('limit', '正文体积超限', field + '.path')
    if (createHash('sha256').update(bytes).digest('hex') !== item.digest)
      fail('semantic', fileType + '摘要不符', field + '.digest')
    return bytes
  }
  const contents = new Set<string>()
  const assets = new Map<string, boolean>()
  manifest.contents.forEach((item, index) => {
    const field = 'contents.' + index
    if (contents.has(item.contentKey)) fail('semantic', '重复正文键', field + '.contentKey')
    contents.add(item.contentKey)
    verify(item, field, '正文')
  })
  manifest.assets.forEach((item, index) => {
    const field = 'assets.' + index
    if (assets.has(item.assetKey)) fail('semantic', '重复资源键', field + '.assetKey')
    const bytes = verify(item, field, '资源')
    assets.set(item.assetKey, supportedPng(bytes))
  })
  if (files.size !== paths.size) fail('semantic', '未声明文件', 'files')
  const pages = indexPages(manifest)
  const bodies = new Map<string, unknown[]>()
  const blockers: { reason: string; path: string }[] = []
  for (const item of manifest.contents) {
    const body = decodeBody(files.get(item.path)!, item.path, pages, contents, assets)
    bodies.set(item.contentKey, body.value)
    blockers.push(...body.blockers)
  }
  return { manifest, bodies, blockers }
}

/** 先检查 ZIP 条目和解压上限，再按原生包 v2 校验清单及正文。 */
export const decodeNativeZip = (archive: Uint8Array) => decodeNativePackage(readNativeZip(archive))
