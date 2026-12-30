/**
 * 将来源 Markdown 转为编辑器节点，再由发布器生成单篇暂存结果。
 * Markdown -> 规范正文 -> BodyBag、跳过或失败
 */
import { ArtimentPublisherError, publishArtiment, type TArtimentBodyBag } from '@groupher/publisher'

import { DocumentImporterError } from '../../../document-importer/error'
import { deserializeMarkdown, type TMarkdownSource } from '../../../document-importer/markdown'
import { extractDocumentSource } from './analyzer/documentFile'
import { consumePromotedHeading, type TDocumentTitleSource } from './documentTitle'

export const MAX_BODY_BAG_BYTES = 5 * 1024 * 1024
export type TDocImportFailed = {
  externalRef: string
  failed: { code: string; message: string; stage: 'source' | 'conversion' }
}
export type TDocImportStageItem =
  | TDocImportFailed
  | { externalRef: string; bodyBag: TArtimentBodyBag }
  | { externalRef: string; skipped: { code: 'content_too_large' } }

const MARKDOWN_SOURCE_BY_FRAMEWORK = {
  docusaurus: 'docusaurus',
  fumadocs: 'fumadocs',
  mkdocs: 'mkdocs-material',
  nextra: 'nextra',
  rspress: 'rspress',
  starlight: 'starlight',
  vitepress: 'vitepress',
} satisfies Record<string, TMarkdownSource>

/**
 * 选择框架对应的 Markdown 方言，未知框架使用 groupher。
 * @example
 * markdownSourceForFramework('mkdocs') // 'mkdocs-material'
 */
export const markdownSourceForFramework = (framework: string): TMarkdownSource =>
  MARKDOWN_SOURCE_BY_FRAMEWORK[framework as keyof typeof MARKDOWN_SOURCE_BY_FRAMEWORK] ?? 'groupher'

/** 提取正文并按来源方言解析，仅在标题来自正文时处理已提升的标题。 */
export const normalizeSource = (
  markdown: string,
  source: TMarkdownSource,
  titleSource: TDocumentTitleSource,
) =>
  consumePromotedHeading(
    deserializeMarkdown(extractDocumentSource(markdown).body, { source }),
    titleSource,
  )

/** 生成 BodyBag，超出容量时返回跳过项，转换失败时返回带来源标识的错误项。 */
export const publishSource = async (
  externalRef: string,
  body: unknown,
): Promise<TDocImportStageItem> => {
  try {
    const bodyBag = await publishArtiment(body)
    if (Buffer.byteLength(JSON.stringify(bodyBag), 'utf8') > MAX_BODY_BAG_BYTES) {
      return { externalRef, skipped: { code: 'content_too_large' } }
    }
    return { bodyBag, externalRef }
  } catch (error) {
    if (
      (error instanceof ArtimentPublisherError || error instanceof DocumentImporterError) &&
      error.code === 'payload_too_large'
    ) {
      return { externalRef, skipped: { code: 'content_too_large' } }
    }
    if (error instanceof ArtimentPublisherError || error instanceof DocumentImporterError) {
      return {
        externalRef,
        failed: { code: error.code, message: error.message, stage: 'conversion' },
      }
    }
    return {
      externalRef,
      failed: {
        code: 'conversion_failed',
        message: error instanceof Error ? error.message : 'Document conversion failed.',
        stage: 'conversion',
      },
    }
  }
}
