/**
 * Adapts Mkdocs sources into the canonical Docs import tree.
 *
 * Business position:
 *
 *   Workspace proxy / Phoenix import job
 *     -> Import module
 *     -> canonical source tree / apply batch
 *     -> Phoenix persistence boundary
 */

import YAML from 'yaml'

import type { TSourceNode, TSourceTree, TSourceWorkspace } from '../../contracts'
import {
  loadTreeDocuments,
  type TDocumentTreeMetadata,
  type TDocumentTreeSource,
} from '../documentFile'
import { asRecord, directoryTree, linkNode, pageNode, scopeNode, sectionNode } from '../helpers'

const navItems = (
  value: unknown,
  root: string,
  documents: ReadonlyMap<string, TDocumentTreeMetadata>,
  parentId: string,
): TSourceNode[] =>
  (Array.isArray(value) ? value : []).flatMap((item): TSourceNode[] => {
    if (typeof item === 'string') {
      const document = documents.get(`${root}/${item}`)
      return document ? [pageNode(document)] : []
    }
    const record = asRecord(item)
    if (!record) return []
    return Object.entries(record).flatMap(([title, target]): TSourceNode[] => {
      if (typeof target === 'string' && /^https?:\/\//.test(target))
        return [linkNode(title, target)]
      if (typeof target === 'string') {
        const document = documents.get(`${root}/${target}`)
        return document ? [pageNode(document, title)] : []
      }
      return [
        sectionNode(
          `nav:${title.toLowerCase()}`,
          title,
          navItems(target, root, documents, parentId),
        ),
      ]
    })
  })

/** Maps MkDocs YAML nav and docs_dir configuration into canonical SourceTree.
 *
 * @see docs/import/bulk-import.md
 */
export const analyzeMkDocs = async (
  workspace: TSourceWorkspace,
  suppliedDocuments?: TDocumentTreeSource,
): Promise<TSourceTree> => {
  const configPath = workspace.files
    .map((file) => file.path)
    .find((file) => /^mkdocs\.ya?ml$/.test(file))!
  const config = asRecord(YAML.parse(await workspace.readText(configPath)))
  const root = typeof config?.docs_dir === 'string' ? config.docs_dir : 'docs'
  const documents = await loadTreeDocuments(workspace, root, suppliedDocuments)
  const navigation = Array.isArray(config?.nav)
    ? [
        scopeNode(
          'nav:docs',
          'Docs',
          '/',
          navItems(config.nav, root, documents, 'nav:docs').map((item) =>
            item.type === 'page' && item.sourcePath === `${root}/index.md`
              ? { ...item, route: '/index' }
              : item,
          ),
        ),
      ]
    : directoryTree(root, documents)

  return {
    navigation,
    schemaVersion: 2,
    source: { configPaths: [configPath], framework: 'mkdocs', root },
  }
}
