/**
 * Adapts Starlight sources into the canonical Docs import tree.
 *
 * Business position:
 *
 *   Workspace proxy / Phoenix import job
 *     -> Import module
 *     -> canonical source tree / apply batch
 *     -> Phoenix persistence boundary
 */

import type { TSourceNode, TSourceTree, TSourceWorkspace } from '../../contracts'
import {
  loadTreeDocuments,
  type TDocumentTreeMetadata,
  type TDocumentTreeSource,
} from '../documentFile'
import { asRecord, linkNode, pageNode, scopeNode, sectionNode } from '../helpers'
import { parseStaticConfig } from '../staticConfig'

/** Maps Starlight sidebar configuration and generated directories into SourceTree.
 *
 * @see docs/import/bulk-import.md
 */
export const analyzeStarlight = async (
  workspace: TSourceWorkspace,
  suppliedDocuments?: TDocumentTreeSource,
): Promise<TSourceTree> => {
  const configPath = workspace.files
    .map((file) => file.path)
    .find((file) => /^astro\.config\.(?:js|mjs|ts)$/.test(file))!
  const config = asRecord(parseStaticConfig(await workspace.readText(configPath), configPath))
  const integrations = Array.isArray(config?.integrations) ? config.integrations : []
  const starlight = integrations.map(asRecord).find((item) => Array.isArray(item?.sidebar))
  const root = 'src/content/docs'
  const documents = await loadTreeDocuments(workspace, root, suppliedDocuments)
  const documentsByRoute = new Map<string, TDocumentTreeMetadata>()
  for (const document of documents.values()) {
    if (!documentsByRoute.has(document.route)) documentsByRoute.set(document.route, document)
  }

  const children: TSourceNode[] = []

  for (const rawItem of Array.isArray(starlight?.sidebar) ? starlight.sidebar : []) {
    const item = asRecord(rawItem)
    if (!item) continue
    const label = String(item.label || 'Untitled')
    if (typeof item.link === 'string') {
      children.push(linkNode(label, item.link))
      continue
    }
    if (typeof item.slug === 'string') {
      const document = documentsByRoute.get(`/${item.slug}`)
      if (document) children.push(pageNode(document, label))
      continue
    }
    const generated = asRecord(item.autogenerate)
    if (typeof generated?.directory === 'string') {
      const generatedDocuments = [...documents.values()]
        .filter((document) => document.sourcePath.startsWith(`${root}/${generated.directory}/`))
        .sort(
          (a, b) =>
            Number(asRecord(a.frontmatter.sidebar)?.order ?? 0) -
            Number(asRecord(b.frontmatter.sidebar)?.order ?? 0),
        )
      children.push(
        sectionNode(
          `directory:${generated.directory}`,
          label,
          generatedDocuments.map((document) => pageNode(document)),
        ),
      )
      continue
    }
    if (Array.isArray(item.items)) {
      const nested = item.items.flatMap((rawChild): TSourceNode[] => {
        const child = asRecord(rawChild)
        if (!child || typeof child.slug !== 'string') return []
        const document = documentsByRoute.get(`/${child.slug}`)
        return document ? [pageNode(document, String(child.label || document.title))] : []
      })
      children.push(sectionNode(`sidebar:${label.toLowerCase()}`, label, nested))
    }
  }

  return {
    navigation: [scopeNode('sidebar:docs', 'Docs', '/', children)],
    schemaVersion: 2,
    source: { configPaths: [configPath], framework: 'starlight', root },
  }
}
