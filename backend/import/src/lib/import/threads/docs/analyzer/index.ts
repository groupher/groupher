/**
 * Framework-neutral Docs source analyzer.
 *
 *   SourceWorkspace
 *        |
 *        +--> detect framework -> framework adapter -> SourceTree
 *        |
 *        `--> shared document parser -----------> SourceAnalysis.documents
 *
 * Framework adapters own source navigation syntax only. Shared document and
 * contract normalization must stay outside adapters.
 *
 * @see docs/import/bulk-import.md
 * @see docs/import/import-architecture.md
 * @see docs/import/markdown-title-normalization.md
 */
import { DocsImportError } from '../../../core/errors'
import {
  SOURCE_ANALYSIS_SCHEMA_VERSION,
  type TSourceAnalysis,
  type TSourceTree,
  type TSourceWorkspace,
} from '../contracts'
import { detectFramework } from './detectFramework'
import type { TDocsFramework } from './detectFramework'
import {
  loadAnalyzedDocuments,
  type TDocumentTreeMetadata,
  type TDocumentTreeSource,
} from './documentFile'
import { analyzeDocusaurus } from './frameworks/docusaurus'
import { analyzeFumadocs } from './frameworks/fumadocs'
import { analyzeMkDocs } from './frameworks/mkdocs'
import { analyzeNextra } from './frameworks/nextra'
import { analyzeRspress } from './frameworks/rspress'
import { analyzeStarlight } from './frameworks/starlight'
import { analyzeVitePress } from './frameworks/vitepress'

const analyzers: Record<
  TDocsFramework,
  (workspace: TSourceWorkspace, documents?: TDocumentTreeSource) => Promise<TSourceTree>
> = {
  docusaurus: analyzeDocusaurus,
  fumadocs: analyzeFumadocs,
  mkdocs: analyzeMkDocs,
  nextra: analyzeNextra,
  rspress: analyzeRspress,
  starlight: analyzeStarlight,
  vitepress: analyzeVitePress,
} as const

const frameworkFor = (workspace: TSourceWorkspace): TDocsFramework => {
  const framework = detectFramework(workspace)
  if (!framework) {
    throw new DocsImportError(
      'unsupported_framework',
      'analyzing',
      'The repository does not contain a supported documentation framework.',
    )
  }
  return framework
}

/** Builds a SourceTree from already parsed document metadata. */
export const analyzeSourceTree = async (
  workspace: TSourceWorkspace,
  documents: ReadonlyMap<string, TDocumentTreeMetadata>,
): Promise<TSourceTree> => analyzers[frameworkFor(workspace)](workspace, documents)

/** Detects the source framework and returns canonical SourceTree and document metadata. */
export const analyzeSourceWorkspace = async (
  workspace: TSourceWorkspace,
): Promise<TSourceAnalysis> => {
  const framework = frameworkFor(workspace)
  const documentsByRoot = new Map<string, ReturnType<typeof loadAnalyzedDocuments>>()
  const loadForRoot = (root: string) => {
    const existing = documentsByRoot.get(root)
    if (existing) return existing
    const documents = loadAnalyzedDocuments(workspace, root)
    documentsByRoot.set(root, documents)
    return documents
  }

  const tree = await analyzers[framework](workspace, loadForRoot)
  const documents = await loadForRoot(tree.source.root)

  return {
    badSmells: [],
    documents: Array.from(documents.values(), (document) => ({
      contentHash: document.contentHash,
      metadataTitle: document.metadataTitle,
      route: document.route,
      sizeBytes: document.sizeBytes,
      sourceRef: document.sourcePath,
      title: document.title,
      titleSource: document.titleSource,
    })),
    schemaVersion: SOURCE_ANALYSIS_SCHEMA_VERSION,
    tree,
  }
}

export { detectFramework }
