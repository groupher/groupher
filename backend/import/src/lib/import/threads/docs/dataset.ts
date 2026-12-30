/**
 * GitHub 和原生包共用的正文存储与摘要规则。
 * 正文键与节点 -> 规范摘要和实例内存储 -> DatasetContent
 */
import { canonicalizeValue } from '@groupher/rich-editor/node'

import type { TBadSmell } from '../../core/contracts'
import { sha256, type PreviewStore } from '../../core/preview-store/previewStore'
import type { ArchiveSource, GitHubSource } from '../../transport/phoenix/attempt'
import { ContractError } from './contracts'
import type { TManifest, TTarget } from './contracts/nativePackageManifest'

export type Collection = TManifest['collections'][number]
export type Group = Collection['tabs'][number]['groups'][number]
export type Entry = Group['pages'][number]
export type ContentLink = TTarget | { contentKey: string }
export type DatasetContent = {
  contentKey: string
  title: string
  bodyRef: string
  sourceDigest: string
  normalizedContentDigest: string
  links: ContentLink[]
  assetKeys: string[]
  identity?: 'unresolved'
}

export type Dataset = {
  schemaVersion: 2
  source: (GitHubSource | Pick<ArchiveSource, 'platform' | 'sourceKey'>) & { revision: string }
  parserVersion: string
  codecVersion: 'plate-v1'
  collections: Collection[]
  contents: DatasetContent[]
  assets: TManifest['assets']
  diagnostics: TBadSmell[]
  nativeManifestDigest?: string
}

/** Blocked image nodes are still part of the semantic digest, even before editor support. */
const canonicalBlocked = (value: unknown): unknown => {
  if (Array.isArray(value)) return value.map(canonicalBlocked)
  if (!value || typeof value !== 'object') return value
  const object = value as Record<string, unknown>
  return Object.fromEntries(
    Object.keys(object)
      .sort()
      .filter((key) => key !== 'id' && key !== '_id')
      .map((key) => [key, canonicalBlocked(object[key])]),
  )
}

/** 按正文规范化结果计算 SHA-256。阻断节点使用保留原始结构的规范化规则。 */
export const normalizedDigest = (body: unknown, rawNodes: boolean) =>
  sha256(JSON.stringify(rawNodes ? canonicalBlocked(body) : canonicalizeValue(body)))

/** 按字符校验正文标题，按 UTF-8 字节校验正文键，按键摘要保存正文，返回包含文件引用和规范摘要的条目。 */
export const storeContent = async (
  store: PreviewStore,
  instanceId: string,
  data: Omit<DatasetContent, 'bodyRef' | 'normalizedContentDigest'>,
  body: unknown,
  blocked = false,
): Promise<DatasetContent> => {
  if (!data.title || data.title.includes('\0') || Array.from(data.title).length > 255) {
    throw new ContractError('contents', 'invalid title or more than 255 characters')
  }
  if (
    !data.contentKey ||
    data.contentKey.includes('\0') ||
    Buffer.byteLength(data.contentKey) > 255
  ) {
    throw new ContractError('contents', 'invalid key or more than 255 bytes')
  }
  const bodyRef = `bodies/${sha256(data.contentKey)}.json`
  const normalizedContentDigest = normalizedDigest(body, blocked)
  await store.putBody(instanceId, bodyRef, JSON.stringify(body))
  return { ...data, bodyRef, normalizedContentDigest }
}
