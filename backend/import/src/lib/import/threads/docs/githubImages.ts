/**
 * 在 Markdown 转换时处理已定位的独立图片块。
 * 来源正文与本地图片定位 -> PNG 校验 -> 正文节点和资产
 */
import { fromMarkdown } from 'mdast-util-from-markdown'
import { mdxFromMarkdown } from 'mdast-util-mdx'
import { mdxjs } from 'micromark-extension-mdxjs'

import { DocumentImporterError } from '../../../document-importer/error'
import {
  deserializeMarkdownResult,
  type TMarkdownSource,
} from '../../../document-importer/markdown'
import type { TBadSmell } from '../../core/contracts'
import { sha256 } from '../../core/preview-store/previewStore'
import type { TSourceWorkspace } from './contracts'
import { supportedPng } from './contracts/nativePackagePng'
import type { Dataset } from './dataset'
import { consumePromotedHeading, type TDocumentTitleSource } from './documentTitle'

// 仅转换静态提示块与参数声明，保留原始内容和链接，不触碰围栏代码。
function fumadocsBlocks(text: string) {
  if (!/<(?:Note|Warning|Tip|Info|ParamField)\b/.test(text)) return text
  let tree
  try {
    tree = fromMarkdown(text, { extensions: [mdxjs()], mdastExtensions: [mdxFromMarkdown()] })
  } catch {
    return text
  }
  for (const node of tree.children.reverse()) {
    if (node.type !== 'mdxJsxFlowElement' || !node.name) continue
    const start = node.position?.start.offset
    const end = node.position?.end.offset
    if (start === undefined || end === undefined) continue
    const tag = node.name
    const fragment = text.slice(start, end)
    if (tag === 'ParamField') {
      const field = fragment.match(
        /^<ParamField (body|path|query|header)="([\w.-]+)" type="([\w.[\]-]+)"( required)?>/,
      )
      if (!field || !fragment.endsWith('</ParamField>')) continue
      const description = fragment.slice(field[0].length, -'</ParamField>'.length).trim()
      const label = [field[1], field[2], field[3], field[4]?.trim()].filter(Boolean).join(' ')
      text = text.slice(0, start) + '`' + label + '`\n\n' + description + text.slice(end)
      continue
    }
    if (node.attributes.length || !['Note', 'Warning', 'Tip', 'Info'].includes(tag)) continue
    if (!fragment.startsWith('<' + tag + '>') || !fragment.endsWith('</' + tag + '>')) continue
    const variant = tag === 'Warning' ? 'warning' : 'info'
    const content = fragment.slice(tag.length + 2, -tag.length - 3)
    text =
      text.slice(0, start) +
      '<Callout type="' +
      variant +
      '">' +
      content +
      '</Callout>' +
      text.slice(end)
  }
  return text
}

const reject = (): never => {
  throw new DocumentImporterError('unresolved_asset', '图片需要可验证的独立 PNG 块')
}

/** 仅处理已经由来源解析器定位的独立图片块，普通正文仍走共享 Markdown 编解码器。 */
export const convertGitHubBody = async (
  markdown: string,
  codec: TMarkdownSource,
  titleSource: TDocumentTitleSource,
  sourceRef: string,
  images: ReadonlyMap<string, string>,
  workspace: TSourceWorkspace,
  diagnostics: TBadSmell[],
) => {
  const body: unknown[] = []
  const assets = new Map<string, Dataset['assets'][number]>()
  const convert = (text: string) => {
    if (!text.trim()) return
    const result = deserializeMarkdownResult(codec === 'fumadocs' ? fumadocsBlocks(text) : text, {
      source: codec,
    })
    for (const warning of result.diagnostics) {
      diagnostics.push({
        code: warning.code,
        level: 'warning',
        sourceRef,
        message: '正文包含无法保留的属性，请核对转换结果',
      })
    }
    body.push(...(body.length ? result.value : consumePromotedHeading(result.value, titleSource)))
  }
  if (!images.size) {
    convert(markdown)
    return { body, assets }
  }
  const tree = fromMarkdown(markdown)
  let cursor = 0
  const resolved = new Map<string, string>()
  for (const paragraph of tree.children) {
    if (paragraph.type !== 'paragraph' || paragraph.children.length !== 1) continue
    const image = paragraph.children[0]
    if (image.type !== 'image') continue
    const path = images.get(image.url)
    const start = paragraph.position?.start.offset
    const end = paragraph.position?.end.offset
    if (!path || image.alt || image.title || start === undefined || end === undefined)
      return reject()
    convert(markdown.slice(cursor, start))
    let assetKey = resolved.get(path)
    if (!assetKey) {
      const bytes = await workspace.readImage?.(path)
      if (!bytes || !supportedPng(bytes)) return reject()
      const digest = sha256(bytes)
      assetKey = digest
      resolved.set(path, assetKey)
      assets.set(assetKey, { assetKey, digest, path })
    }
    body.push({ type: 'img', assetKey, children: [{ text: '' }] })
    cursor = end
  }
  convert(markdown.slice(cursor))
  if (!assets.size) return reject()
  return { body, assets }
}
