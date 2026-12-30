import { ArtimentPublisherError } from './error'

export type TDocImage = {
  type: 'img'
  assetPublicRef: string
  children: [{ text: '' }]
  id?: string
  _id?: string
}

/** 检查图片引用格式。例如 asset_diagram 合法，图片 URL 会被拒绝。 */
export const validImageRef = (ref: unknown): ref is string =>
  typeof ref === 'string' && /^asset_[a-zA-Z0-9_-]{1,74}$/.test(ref)

const invalidImage = (): never => {
  throw new ArtimentPublisherError('invalid_value', 'Invalid or unsupported Docs image node.')
}

const image = (node: Record<string, unknown>): TDocImage => {
  if (
    !validImageRef(node.assetPublicRef) ||
    Object.keys(node).some(
      (key) => !['type', 'assetPublicRef', 'children', 'id', '_id'].includes(key),
    ) ||
    ['id', '_id'].some((key) => key in node && typeof node[key] !== 'string') ||
    !Array.isArray(node.children) ||
    node.children.length !== 1 ||
    node.children[0]?.text !== '' ||
    Object.keys(node.children[0]).length !== 1
  )
    return invalidImage()
  return node as TDocImage
}

export type TDocPart = { image: TDocImage } | { blocks: unknown[] }

// 内置 Plate 编解码器只处理文本块。图片保留在独立的顶层位置，不送入有损转换。
/** 按正文顺序拆分顶层图片和连续文本块。无图片时返回 null，图片结构错误时抛出 invalid_value。 */
export const splitDocImages = (value: unknown): TDocPart[] | null => {
  if (!Array.isArray(value)) return null
  const parts: TDocPart[] = []
  let blocks: unknown[] = []
  for (const node of value) {
    if (node?.type !== 'img') {
      blocks.push(node)
      continue
    }
    if (blocks.length) parts.push({ blocks })
    parts.push({ image: image(node) })
    blocks = []
  }
  if (!parts.length) return null
  if (blocks.length) parts.push({ blocks })
  return parts
}
