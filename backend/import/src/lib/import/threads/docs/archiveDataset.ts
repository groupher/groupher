/**
 * 按领取信息核对归档摘要和来源键，按正文键复用跨集合页面。
 * R2 ZIP -> 原生包校验 -> Dataset 与预览文件
 */
import type { R2Bucket } from '@cloudflare/workers-types'

import { sha256, type PreviewStore } from '../../core/preview-store/previewStore'
import type { ArchiveSource } from '../../transport/phoenix/attempt'
import { decodeNativePackage, packageLimits } from './contracts/nativePackage'
import { fail } from './contracts/nativePackageInput'
import { readNativeZip } from './contracts/nativePackageZip'
import { storeContent, type ContentLink, type Dataset, type Entry } from './dataset'

const references = (body: unknown[], pages: Map<string, string>) => {
  const links: ContentLink[] = []
  const assets = new Set<string>()
  const visit = (value: unknown) => {
    const node = value as Record<string, unknown>
    if (node.type === 'img') assets.add(node.assetKey as string)
    if (node.type === 'a' && node.target && typeof node.target === 'object') {
      const target = node.target as {
        sourceCollectionKey?: string
        nodeKey?: string
        contentKey?: string
      }
      if (target.sourceCollectionKey && target.nodeKey) {
        const { sourceCollectionKey, nodeKey } = target
        const contentKey = pages.get(JSON.stringify([sourceCollectionKey, nodeKey]))!
        links.push({ sourceCollectionKey, nodeKey, contentKey })
      } else links.push({ contentKey: target.contentKey! })
    }
    if (Array.isArray(node.children)) node.children.forEach(visit)
  }
  body.forEach(visit)
  return { links, assetKeys: [...assets] }
}

const packageRoot = (instanceId: string) => `import/previews/${instanceId}/dataset/package/`

/** 原始文件仅向 Phoenix 提供，清单最后写入以标记文件集完整。 */
const persistPackage = async (
  bucket: R2Bucket,
  instanceId: string,
  files: ReadonlyMap<string, Uint8Array>,
) => {
  const persist = async (path: string, bytes: Uint8Array) => {
    const key = packageRoot(instanceId) + path
    const result = await bucket.put(key, bytes, { onlyIf: { etagDoesNotMatch: '*' } })
    if (!result) {
      const current = await bucket.get(key)
      if (!current || sha256(new Uint8Array(await current.arrayBuffer())) !== sha256(bytes)) {
        throw new Error('Immutable package file changed.')
      }
    }
  }
  for (const [path, bytes] of files) {
    if (path !== 'manifest.json') await persist(path, bytes)
  }
  await persist('manifest.json', files.get('manifest.json')!)
}

/** 复核归档字节和来源身份，保存预览文件并返回包含阻断信息的 Dataset。 */
export const archiveDataset = async (
  bucket: R2Bucket,
  store: PreviewStore,
  instanceId: string,
  source: ArchiveSource,
): Promise<Dataset> => {
  const archive = await bucket.get(source.artifactRef)
  if (!archive || archive.size > packageLimits.compressed)
    return fail('archive', '归档不可用', 'zip')
  const bytes = new Uint8Array(await archive.arrayBuffer())
  if (sha256(bytes) !== source.digest) return fail('archive', '归档摘要不符', 'zip')
  const files = readNativeZip(bytes)
  const { manifest, bodies, blockers } = decodeNativePackage(files)
  if (manifest.sourceKey !== source.sourceKey) return fail('semantic', '来源键不一致', 'sourceKey')

  if (!manifest.contents.length || manifest.contents.length > 300) {
    return fail('limit', '正文数量超限', 'contents')
  }
  const pages = new Map<string, string>()
  const titles = new Map<string, string>()
  const visit = (sourceCollectionKey: string, entry: Entry) => {
    if (entry.type === 'group') entry.pages.forEach((child) => visit(sourceCollectionKey, child))
    if (entry.type !== 'page') return
    pages.set(JSON.stringify([sourceCollectionKey, entry.nodeKey]), entry.contentKey)
    if (!titles.has(entry.contentKey)) titles.set(entry.contentKey, entry.title)
  }
  for (const collection of manifest.collections) {
    for (const tab of collection.tabs) {
      for (const group of tab.groups)
        group.pages.forEach((entry) => visit(collection.sourceCollectionKey, entry))
    }
  }

  const dataset: Dataset = {
    schemaVersion: 2,
    source: { platform: 'archive', revision: source.digest, sourceKey: source.sourceKey },
    nativeManifestDigest: sha256(files.get('manifest.json')!),
    codecVersion: 'plate-v1',
    parserVersion: 'native-v2',
    collections: manifest.collections,
    contents: [],
    assets: manifest.assets,
    diagnostics: blockers.map((item) => ({
      code: 'unsupported_image',
      level: 'error',
      message: item.reason,
      path: item.path,
    })),
  }
  for (const item of manifest.contents) {
    const body = bodies.get(item.contentKey)!
    const refs = references(body, pages)
    dataset.contents.push(
      await storeContent(
        store,
        instanceId,
        {
          contentKey: item.contentKey,
          title: titles.get(item.contentKey) ?? item.contentKey,
          sourceDigest: item.digest,
          ...refs,
        },
        body,
        refs.assetKeys.length > 0,
      ),
    )
  }
  await persistPackage(bucket, instanceId, files)
  return dataset
}
