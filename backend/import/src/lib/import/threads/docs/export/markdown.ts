/**
 * 将冻结的正文引用改写为包内相对路径，保留导出损失记录。
 * 原生包与损失报告 -> 正文和引用转换 -> Markdown 文件集
 */
import { createHash } from 'node:crypto'

import { serializeMarkdown } from '@groupher/rich-editor/node'

import type { decodeNativePackage } from '../contracts/nativePackage'
import { fail } from '../contracts/nativePackageInput'
import type { TTarget } from '../contracts/nativePackageManifest'
import { validAnchor } from '../linkAnchor'
import type { TExportInput } from './request'

type TPackage = ReturnType<typeof decodeNativePackage>
type TNode = Record<string, unknown>

const invalid = (): never => fail('semantic', '无法保真生成 Markdown', 'contents')

function markdownBody(
  nodes: unknown[],
  paths: ReadonlyMap<string, string>,
  assets: ReadonlyMap<string, string>,
  pages: ReadonlyMap<string, string>,
) {
  const links: { target: Partial<TTarget>; path: string; anchor?: string }[] = []
  const images: { assetKey: string; path: string }[] = []
  const visit = (input: unknown, path: string): TNode => {
    const node = { ...(input as TNode) }
    if (node.type === 'a' && typeof node.target === 'object') {
      const target = node.target as Partial<TTarget>
      // v2 解码已确认目标。按正式页定位，不能按标题、slug 或文件名猜测。
      const key =
        target.contentKey ?? pages.get(JSON.stringify([target.sourceCollectionKey, target.nodeKey]))
      const destination = key && paths.get(key)
      if (!destination) return invalid()
      const anchor = node.anchor
      if (anchor !== undefined && !validAnchor(anchor)) return invalid()
      links.push({ target, path, ...(anchor ? { anchor } : {}) })
      delete node.target
      delete node.anchor
      node.url = anchor ? destination + '#' + anchor : destination
    }
    if (Array.isArray(node.children)) {
      node.children = node.children.map((child, index) => visit(child, path + '.children.' + index))
    }
    return node
  }

  const blocks: string[] = []
  let text: TNode[] = []
  const flush = () => {
    if (!text.length) return
    const markdown = serializeMarkdown(text)
    if (!markdown.trim() && text.some((node) => node.type !== 'p')) invalid()
    blocks.push(markdown)
    text = []
  }
  nodes.forEach((input, index) => {
    const node = input as TNode
    if (node.type !== 'img') {
      text.push(visit(input, String(index)))
      return
    }
    flush()
    const key = node.assetKey as string
    const asset = assets.get(key)
    if (!asset) return invalid()
    images.push({ assetKey: key, path: String(index) })
    blocks.push('![image](../' + asset + ')')
  })
  flush()
  const markdown = blocks.join('\n\n')
  for (const { assetKey } of images) {
    if (!markdown.includes('](../' + assets.get(assetKey) + ')')) return invalid()
  }
  return { bytes: Buffer.from(markdown), links, images }
}

/** 将包内正文转为 Markdown，核对本地链接和图片目标后返回导出文件集。 */
export function markdownFiles(pkg: TPackage, input: TExportInput) {
  const { manifest, bodies } = pkg
  const output = new Map<string, Uint8Array>()
  const assets = new Map(manifest.assets.map((item) => [item.assetKey, item.path]))
  for (const path of assets.values()) output.set(path, input.files.get(path)!)

  const paths = new Map<string, string>()
  const pages = new Map<string, string>()
  manifest.contents.forEach((item, index) =>
    paths.set(item.contentKey, 'page-' + (index + 1) + '.md'),
  )
  for (const collection of manifest.collections) {
    const queue = collection.tabs.flatMap((tab) => tab.groups.flatMap((group) => group.pages))
    for (const node of queue) {
      if (node.type === 'group') queue.push(...node.pages)
      if (node.type === 'page') {
        pages.set(JSON.stringify([collection.sourceCollectionKey, node.nodeKey]), node.contentKey)
      }
    }
  }

  const contents = manifest.contents.map(({ contentKey }) => {
    const path = 'content/' + paths.get(contentKey)
    const value = bodies.get(contentKey)
    if (!value) return invalid()
    const { bytes, links, images } = markdownBody(value, paths, assets, pages)
    output.set(path, bytes)
    return {
      contentKey,
      path,
      digest: createHash('sha256').update(bytes).digest('hex'),
      links,
      images,
    }
  })
  // 单一清单保留共享关系、嵌套结构、隐藏标记、Pin 和 Link，正文文件仅生成一次。
  const navigation = {
    version: 1,
    format: 'markdown',
    scope: manifest.scope,
    sourceKey: manifest.sourceKey,
    collections: manifest.collections,
    contents,
    assets: manifest.assets,
    losses: input.losses,
  }
  output.set('manifest.json', Buffer.from(JSON.stringify(navigation)))
  output.set(
    'losses.md',
    Buffer.from(
      [
        '# Markdown 导出损失报告',
        '',
        'Markdown 用于交换。原生节点身份、编辑属性和扩展样式可能无法保留。导航、共享关系、链接和资源引用见 manifest.json。',
        '',
        ...input.losses.map((loss) => '- ' + loss.code + ' × ' + loss.count),
        '',
      ].join('\n'),
    ),
  )
  return output
}
