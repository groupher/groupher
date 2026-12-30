/**
 * 按 v2 字段约束解码清单，跨文件引用由原生包校验器核对。
 * 清单对象 -> 集合、导航与资产字段校验 -> TManifest
 */
import { validAnchor } from '../linkAnchor'
import { checkPath, fail, packageLimits } from './nativePackageInput'

type TFields = Record<string, unknown>
type TNode = { nodeKey: string; title: string }
export type TTarget = { sourceCollectionKey: string; nodeKey: string; contentKey: string }
type TEntry =
  | (TNode & { type: 'page'; contentKey: string; hidden?: boolean; unlisted?: boolean })
  | (TNode & { type: 'link'; target: TTarget; anchor?: string })
  | (TNode & { type: 'group'; pages: TEntry[] })
type TGroup = TNode & { pages: TEntry[] }
type TFile = { path: string; digest: string }

const object = (value: unknown, path: string, fields: string[]): TFields => {
  if (!value || typeof value !== 'object' || Array.isArray(value))
    return fail('schema', '对象无效', path)
  const input = value as TFields
  for (const key of Object.keys(input)) {
    if (!fields.includes(key)) {
      const reason =
        key === 'tabs' && !path ? '旧顶层导航' : key === 'token' ? '禁止凭据' : '未知字段'
      fail('schema', reason, path ? path + '.' + key : key)
    }
  }
  return input
}

const text = (value: unknown, path: string, reason: string, max = 1024): string => {
  if (typeof value !== 'string' || !value.length) return fail('schema', reason, path)
  if (value.length > max) fail('limit', '字段过长', path)
  if (
    /(?:^|\.)(?:contentKey|assetKey|sourceCollectionKey|nodeKey)$/.test(path) &&
    (Buffer.byteLength(value) > 255 || value.includes('\0'))
  )
    fail('limit', '字段过长', path)
  return value
}

const list = <T>(value: unknown, path: string, decode: (item: unknown, path: string) => T): T[] => {
  if (!Array.isArray(value)) return fail('schema', '数组无效', path)
  return value.map((item, index) => decode(item, path + '.' + index))
}

const node = (input: TFields, path: string): TNode => ({
  nodeKey: text(input.nodeKey, path + '.nodeKey', '缺少节点键'),
  title: text(input.title, path + '.title', '缺少标题', 2048),
})

const target = (value: unknown, path: string): TTarget => {
  const input = object(value, path, ['sourceCollectionKey', 'nodeKey', 'contentKey'])
  return {
    sourceCollectionKey: text(
      input.sourceCollectionKey,
      path + '.sourceCollectionKey',
      '缺少导航目标',
    ),
    nodeKey: text(input.nodeKey, path + '.nodeKey', '缺少导航目标'),
    contentKey: text(input.contentKey, path + '.contentKey', '缺少导航目标'),
  }
}

const file = (input: TFields, path: string, fileType: string): TFile => {
  const name = text(input.path, path + '.path', fileType + '路径')
  checkPath(name, path + '.path', fileType + '路径')
  return { path: name, digest: text(input.digest, path + '.digest', '缺少摘要') }
}

/** 按 v2 格式读取范围、来源键、正文、资产和集合，字段不合法时报告具体路径。 */
export const decodeManifest = (value: unknown) => {
  const input = object(value, '', [
    'version',
    'sourceKey',
    'scope',
    'contents',
    'assets',
    'collections',
  ])
  if (input.version !== 2) fail('schema', '版本', 'version')
  const scope = input.scope
  if (scope !== 'public' && scope !== 'draft') return fail('schema', '范围', 'scope')
  const sourceKey = text(input.sourceKey, 'sourceKey', '缺少来源键')
  const contents = list(input.contents, 'contents', (value, path) => {
    const item = object(value, path, ['contentKey', 'codec', 'path', 'digest'])
    if (item.codec !== 'plate-v1') fail('schema', '正文编码', path + '.codec')
    return {
      ...file(item, path, '正文'),
      contentKey: text(item.contentKey, path + '.contentKey', '缺少正文键'),
      codec: 'plate-v1' as const,
    }
  })
  const assets = list(input.assets, 'assets', (value, path) => {
    const item = object(value, path, ['assetKey', 'path', 'digest'])
    return {
      ...file(item, path, '资源'),
      assetKey: text(item.assetKey, path + '.assetKey', '缺少资源键'),
    }
  })
  if (!Array.isArray(input.collections) || !input.collections.length)
    fail('schema', '空集合列表', 'collections')
  let count = 0
  const countNode = (path: string, depth: number) => {
    if (depth > packageLimits.depth) fail('limit', '导航深度超限', path)
    if (++count > packageLimits.nodes) fail('limit', '导航节点超限', path)
  }

  const entry = (value: unknown, path: string, depth: number): TEntry => {
    countNode(path, depth)
    const nodeType = (value as TFields | null)?.type
    if (nodeType === 'group') {
      const item = object(value, path, ['type', 'nodeKey', 'title', 'pages'])
      return {
        ...node(item, path),
        type: nodeType,
        pages: list(item.pages, path + '.pages', (child, childPath) =>
          entry(child, childPath, depth + 1),
        ),
      }
    }
    if (nodeType === 'link') {
      const item = object(value, path, ['type', 'nodeKey', 'title', 'target', 'anchor'])
      const link: TEntry = {
        ...node(item, path),
        type: nodeType,
        target: target(item.target, path + '.target'),
      }
      if (item.anchor === undefined) return link
      if (!validAnchor(item.anchor)) return fail('schema', '链接锚点无效', path + '.anchor')
      return { ...link, anchor: item.anchor }
    }
    if (nodeType !== 'page') return fail('schema', '节点类型', path + '.type')
    const item = object(value, path, [
      'type',
      'nodeKey',
      'title',
      'contentKey',
      'hidden',
      'unlisted',
    ])
    const flags: { hidden?: boolean; unlisted?: boolean } = {}
    for (const key of ['hidden', 'unlisted'] as const) {
      const flag = item[key]
      if (flag === undefined) continue
      if (typeof flag !== 'boolean')
        return fail(
          'schema',
          key === 'hidden' ? '隐藏标志类型' : '未列出标志类型',
          path + '.' + key,
        )
      flags[key] = flag
    }
    return {
      ...node(item, path),
      type: nodeType,
      contentKey: text(item.contentKey, path + '.contentKey', '缺少正文键'),
      ...flags,
    }
  }

  const group = (value: unknown, path: string): TGroup => {
    countNode(path, 2)
    const item = object(value, path, ['nodeKey', 'title', 'pages'])
    return {
      ...node(item, path),
      pages: list(item.pages, path + '.pages', (child, childPath) => entry(child, childPath, 3)),
    }
  }
  const collections = list(input.collections, 'collections', (value, path) => {
    const item = object(value, path, ['sourceCollectionKey', 'slug', 'title', 'tabs', 'pins'])
    return {
      sourceCollectionKey: text(
        item.sourceCollectionKey,
        path + '.sourceCollectionKey',
        '缺少集合键',
      ),
      title: text(item.title, path + '.title', '缺少标题', 2048),
      slug: text(item.slug, path + '.slug', '缺少 slug'),
      tabs: list(item.tabs, path + '.tabs', (value, path) => {
        countNode(path, 1)
        const tab = object(value, path, ['nodeKey', 'title', 'groups'])
        return { ...node(tab, path), groups: list(tab.groups, path + '.groups', group) }
      }),
      pins: list(item.pins, path + '.pins', (value, path) => {
        countNode(path, 1)
        const pin = object(value, path, ['nodeKey'])
        return { nodeKey: text(pin.nodeKey, path + '.nodeKey', '缺少节点键') }
      }),
    }
  })
  return { version: 2 as const, scope, sourceKey, contents, assets, collections }
}

export type TManifest = ReturnType<typeof decodeManifest>
