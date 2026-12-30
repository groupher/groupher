import type { TRichEditorValue } from '@groupher/rich-editor'

export type TImageScope = { articleId: string; community: string; collectionId: string } & (
  | { source: 'public' }
  | { source: 'workingCopy'; workingCopyId: string }
  | { source: 'snapshot'; snapshotId: string }
  | { source: 'version'; versionId: string }
)

type TPart =
  | { type: 'image'; key: string; ref: string; node: TRichEditorValue[number] }
  | { type: 'text'; key: string; value: TRichEditorValue }

const validRef = (value: unknown): value is string =>
  typeof value === 'string' && /^asset_[a-zA-Z0-9_-]{1,74}$/.test(value)

/** 按文章、社区、集合及版本范围构造图片读取地址。引用或必要身份缺失时返回 null，读取权限由服务端核验。 */
export function imageUrl(ref: string, scope?: TImageScope): string | null {
  if (!validRef(ref) || !scope?.articleId || !scope.community || !scope.collectionId) return null
  const params = new URLSearchParams({
    articleId: scope.articleId,
    community: scope.community,
    collectionId: scope.collectionId,
  })
  if (scope.source === 'workingCopy') {
    if (!scope.workingCopyId) return null
    params.set('workingCopyId', scope.workingCopyId)
  } else if (scope.source === 'snapshot') {
    if (!scope.snapshotId) return null
    params.set('snapshotId', scope.snapshotId)
  } else if (scope.source === 'version') {
    if (!scope.versionId) return null
    params.set('versionId', scope.versionId)
  } else if (scope.source !== 'public') return null
  return '/api/docs/assets/' + ref + '?' + params.toString()
}

const hasNestedImage = (node: unknown): boolean => {
  if (!node || typeof node !== 'object') return false
  if ('type' in node && (node.type === 'img' || node.type === 'image')) return true
  return 'children' in node && Array.isArray(node.children) && node.children.some(hasNestedImage)
}

/** 图片节点原样保留，编辑器仅接收连续文本块。null 表示不能安全编辑。 */
export function splitBody(value: TRichEditorValue): TPart[] | null {
  const parts: TPart[] = []
  let blocks: TRichEditorValue = []
  const occurrences = new Map<string, number>()
  let boundary = 'start'
  for (const node of value) {
    if (!node || typeof node !== 'object') return null
    if (node.type !== 'img') {
      if (hasNestedImage(node)) return null
      blocks.push(node)
      continue
    }
    if (
      !validRef(node.assetPublicRef) ||
      Object.keys(node).some(
        (key) => !['type', 'assetPublicRef', 'children', 'id', '_id'].includes(key),
      ) ||
      ['id', '_id'].some((key) => key in node && typeof node[key] !== 'string') ||
      !Array.isArray(node.children) ||
      node.children.length !== 1 ||
      node.children[0]?.text !== '' ||
      Object.keys(node.children[0]).length !== 1
    )
      return null
    if (blocks.length) parts.push({ type: 'text', key: 'text:' + boundary, value: blocks })
    const identity = String(node.id ?? node._id ?? node.assetPublicRef)
    const occurrence = occurrences.get(identity) ?? 0
    occurrences.set(identity, occurrence + 1)
    boundary = identity + ':' + occurrence
    parts.push({ type: 'image', key: 'image:' + boundary, ref: node.assetPublicRef, node })
    blocks = []
  }
  if (blocks.length || !parts.length)
    parts.push({ type: 'text', key: 'text:' + boundary, value: blocks })
  return parts
}

/** 按分段索引替换指定文本块并还原正文，图片节点及其他段落保持原顺序。 */
export const replaceText = (
  parts: TPart[],
  index: number,
  value: TRichEditorValue,
): TRichEditorValue =>
  parts.flatMap((part, i) => {
    if (part.type === 'image') return [part.node]
    return i === index ? value : part.value
  })
