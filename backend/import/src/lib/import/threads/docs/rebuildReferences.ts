/**
 * 按冻结计划中的授权定位恢复正文链接和图片。
 * 来源节点与授权映射 -> 目标匹配 -> 可发布正文
 */
import { ContractError } from './contracts'
import type { TTarget } from './contracts/nativePackageManifest'
import { validAnchor } from './linkAnchor'

export type ResolvedReferences = {
  /** 来源正文的集合由冻结计划给出，不能从目标 slug 或正文标题推断。 */
  sourceCollectionKey?: string
  links: readonly (TTarget & { href: string })[]
  assets: Readonly<Record<string, string>>
}

const invalid = (reason: string): never => {
  throw new ContractError('body', reason)
}

const encodedSegment = (value: string): boolean => {
  if (!/^(?:[\w.~-]|%[0-9A-Fa-f]{2})+$/.test(value)) return false
  try {
    const decoded = decodeURIComponent(value)
    return (
      decoded !== '.' &&
      decoded !== '..' &&
      !/[\\/]/.test(decoded) &&
      !Array.from(decoded).some((char) => char.charCodeAt(0) < 32 || char.charCodeAt(0) === 127)
    )
  } catch {
    return false
  }
}

const targetHref = (target: Partial<TTarget>, references: ResolvedReferences): string => {
  const { sourceCollectionKey, nodeKey, contentKey } = target
  if (
    Object.keys(target).some(
      (key) => !['sourceCollectionKey', 'nodeKey', 'contentKey'].includes(key),
    ) ||
    Object.values(target).some((value) => typeof value !== 'string' || !value) ||
    Boolean(sourceCollectionKey) !== Boolean(nodeKey) ||
    (!nodeKey && !contentKey)
  ) {
    return invalid('incomplete internal reference')
  }
  const candidates = references.links.filter((link) =>
    nodeKey
      ? link.sourceCollectionKey === sourceCollectionKey && link.nodeKey === nodeKey
      : link.contentKey === contentKey,
  )
  // 显式定位禁止回退。仅内容键时先检查来源集合，再检查全局唯一性。
  const local =
    !nodeKey && references.sourceCollectionKey
      ? candidates.filter((link) => link.sourceCollectionKey === references.sourceCollectionKey)
      : []
  const matches = local.length ? local : candidates
  if (matches.length !== 1 || (contentKey && matches[0].contentKey !== contentKey)) {
    return invalid('ambiguous or missing target')
  }
  const { href } = matches[0]
  const route = /^\/([^/]+)\/doc\?collection=([^&]+)&node=([^&]+)$/.exec(href)
  if (!route || !route.slice(1).every(encodedSegment)) {
    return invalid('invalid destination')
  }
  return href
}

/** Rewrite a copy only after Phoenix resolves and authorizes the destination identities. */
export const rebuildReferences = (body: unknown, references: ResolvedReferences): unknown[] => {
  if (!Array.isArray(body)) return invalid('expected Plate array')
  const visit = (input: unknown, depth: number): Record<string, unknown> => {
    if (depth > 128 || !input || typeof input !== 'object' || Array.isArray(input)) {
      return invalid('invalid node')
    }
    const node = { ...input } as Record<string, unknown>
    if (node.type === 'img') {
      const key = node.assetKey
      if (depth !== 0 || typeof key !== 'string' || !Object.hasOwn(references.assets, key)) {
        return invalid('unbound or nested image')
      }
      const ref = references.assets[key]
      if (!/^asset_[a-zA-Z0-9_-]+$/.test(ref) || ref.length > 80 || 'assetPublicRef' in node) {
        return invalid('invalid asset reference')
      }
      delete node.assetKey
      node.assetPublicRef = ref
    }
    if (node.type === 'a' && 'target' in node) {
      if (!node.target || typeof node.target !== 'object' || Array.isArray(node.target)) {
        return invalid('invalid internal reference')
      }
      if ('url' in node) return invalid('mixed link targets')
      const href = targetHref(node.target as Partial<TTarget>, references)
      const anchor = node.anchor
      if (anchor !== undefined && !validAnchor(anchor)) {
        return invalid('invalid anchor')
      }
      node.url = anchor ? href + '#' + anchor : href
      delete node.anchor
      delete node.target
    }
    if (Array.isArray(node.children))
      node.children = node.children.map((child) => visit(child, depth + 1))
    return node
  }
  return body.map((node) => visit(node, 0))
}
