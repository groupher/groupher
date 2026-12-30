/**
 * 按固定提交和受信文档根分析 GitHub 来源，保留导航诊断。
 * 来源工作区 -> 导航与正文转换 -> Dataset 和预览产物
 */
import { DocumentImporterError } from '../../../document-importer/error'
import { sha256, type PreviewStore } from '../../core/preview-store/previewStore'
import type { GitHubSource } from '../../transport/phoenix/attempt'
import { parseDocument } from './analyzer/documentFile'
import {
  ContractError,
  type TSourceNode,
  type TSourcePage,
  type TSourceWorkspace,
} from './contracts'
import { hasControl } from './contracts/nativePackageInput'
import type { TTarget } from './contracts/nativePackageManifest'
import { storeContent, type Dataset, type Entry, type Group } from './dataset'
import { convertGitHubBody } from './githubImages'
import { markdownSourceForFramework } from './publisher'
import { parseGitHubNavigation, type TGitHubLink } from './sources'

/** Store internal links as source coordinates, preserving anchors outside the target key. */
const replaceLinks = (
  body: unknown[],
  links: Map<string, { target: TTarget; anchor?: string }>,
  lookup: (href: string) => void,
) => {
  const used = new Set<string>()
  const visit = (input: unknown) => {
    const node = input as Record<string, unknown>
    if (node.type === 'a' && typeof node.url === 'string') {
      if (!links.has(node.url)) lookup(node.url)
      const match = links.get(node.url)
      if (match) {
        used.add(node.url)
        node.target = match.target
        if (match.anchor) node.anchor = match.anchor
        delete node.url
      }
    }
    if (Array.isArray(node.children)) node.children.forEach(visit)
  }
  body.forEach(visit)
  return used
}

/** GitHub paths locate this snapshot only. They must not be used to infer long-term mappings. */
export const githubDataset = async (
  store: PreviewStore,
  instanceId: string,
  source: GitHubSource,
  workspace: TSourceWorkspace,
): Promise<Dataset> => {
  const { tree, links, images, excluded, badSmells, navigationLinks, resolveBodyLink } =
    await parseGitHubNavigation(workspace, {
      root: source.contentRoot,
    })
  if (tree.source.root !== source.contentRoot)
    throw new ContractError('contentRoot', 'root mismatch')
  const pages = new Map<string, TSourcePage>()
  const sourceCollectionKey = 'github'
  const diagnostics = [
    ...badSmells.map((item) => ({
      ...item,
      message:
        /[?#]|:\/\/|@/.test(item.message) || hasControl(item.message)
          ? '来源引用需要人工核对'
          : item.message,
    })),
    ...excluded.map((item) => ({
      code: 'excluded_source',
      sourceRef: item.sourceRef,
      level: 'warning' as const,
      message: item.reason,
    })),
  ]
  const excludedPaths = new Set(excluded.map((item) => item.sourceRef))
  // 先收集正式位置，让导航 Link 可以指向后续 Tab 或嵌套组。
  const collectPages = (node: TSourceNode) => {
    if (node.type === 'page') {
      if (excludedPaths.has(node.sourcePath) || pages.has(node.sourcePath)) {
        throw new ContractError('navigation', 'excluded or duplicate page')
      }
      pages.set(node.sourcePath, node)
    } else if (node.type !== 'link') node.pages.forEach(collectPages)
  }
  tree.navigation.forEach(collectPages)
  const entry = (node: TSourceNode): Entry[] => {
    const { sourceId: nodeKey, title } = node
    if (node.type === 'page') {
      return [
        {
          type: 'page',
          nodeKey,
          title,
          contentKey: node.sourcePath,
          unlisted: node.navigationStatus === 'unlisted',
        },
      ]
    }
    if (node.type === 'link') {
      const reference = navigationLinks.get(nodeKey)
      const page = reference && pages.get(reference.target)
      if (reference && page) {
        return [
          {
            type: 'link',
            nodeKey,
            title,
            anchor: reference.anchor,
            target: { sourceCollectionKey, nodeKey: page.sourceId, contentKey: page.sourcePath },
          },
        ]
      }
      diagnostics.push({
        sourceRef: nodeKey,
        code: 'unsupported_navigation_link',
        level: 'error',
        message: '导航链接需要人工核对',
      })
      return []
    }
    return [{ type: 'group', nodeKey, title, pages: node.pages.flatMap(entry) }]
  }
  const tabs = tree.navigation.map((scope) => {
    if (scope.type !== 'scope') throw new ContractError('navigation', 'expected scope')
    const groups: Group[] = []
    let direct: Group | undefined
    for (const item of scope.pages) {
      if (item.type === 'section') {
        groups.push({ nodeKey: item.sourceId, title: item.title, pages: item.pages.flatMap(entry) })
        direct = undefined
      } else {
        if (!direct) {
          direct = {
            nodeKey: 'group:' + sha256(JSON.stringify([scope.sourceId, groups.length])),
            title: scope.title,
            pages: [],
          }
          groups.push(direct)
        }
        direct.pages.push(...entry(item))
      }
    }
    return { nodeKey: scope.sourceId, title: scope.title, groups }
  })
  const dataset: Dataset = {
    schemaVersion: 2,
    source: { ...source, revision: workspace.revision },
    parserVersion: 'github-v1',
    codecVersion: 'plate-v1',
    collections: [
      { sourceCollectionKey, title: source.repo, slug: source.repo.split('/')[1], tabs, pins: [] },
    ],
    contents: [],
    assets: [],
    diagnostics,
  }
  if (!pages.size || pages.size > 300)
    throw new ContractError('navigation', 'expected 1 to 300 pages')
  const codec = markdownSourceForFramework(tree.source.framework)
  const sizes = new Map(workspace.files.map((file) => [file.path, file.sizeBytes]))
  const imagePaths = new Map<string, Map<string, string>>()
  for (const image of images) {
    const paths = imagePaths.get(image.sourceRef) ?? new Map()
    paths.set(image.href, image.target)
    imagePaths.set(image.sourceRef, paths)
  }
  const assets = new Map<string, Dataset['assets'][number]>()
  const knownUrls = new Map<string, Set<string>>()
  const internalLinks = new Map<string, TGitHubLink[]>()
  for (const link of links) {
    const urls = knownUrls.get(link.sourceRef) ?? new Set<string>()
    urls.add(link.href)
    knownUrls.set(link.sourceRef, urls)
    if (link.type !== 'internal') continue
    const refs = internalLinks.get(link.sourceRef) ?? []
    refs.push(link)
    internalLinks.set(link.sourceRef, refs)
  }
  for (const [sourceRef, page] of pages) {
    const markdown = await workspace.readText(sourceRef)
    const document = parseDocument(sourceRef, markdown, source.contentRoot, sizes.get(sourceRef)!)
    const linkMap = new Map<string, { target: TTarget; anchor?: string }>()
    const targets: TTarget[] = []
    const addLink = (link: TGitHubLink) => {
      const destination = pages.get(link.target!)
      if (!destination) throw new ContractError('links', 'missing internal target')
      const target = {
        sourceCollectionKey,
        nodeKey: destination.sourceId,
        contentKey: destination.sourcePath,
      }
      linkMap.set(link.href, { target, anchor: link.anchor })
      targets.push(target)
    }
    for (const link of internalLinks.get(sourceRef) ?? []) addLink(link)
    let value: unknown
    let blocked = false
    let assetKeys: string[] = []
    try {
      const { body, assets: localAssets } = await convertGitHubBody(
        document.body,
        codec,
        document.titleSource,
        sourceRef,
        imagePaths.get(sourceRef) ?? new Map(),
        workspace,
        diagnostics,
      )
      const checked = knownUrls.get(sourceRef) ?? new Set<string>()
      const used = replaceLinks(body, linkMap, (href) => {
        if (checked.has(href)) return
        checked.add(href)
        const before = badSmells.length
        resolveBodyLink(sourceRef, href)
        const link = links.at(-1)!
        if (link.type === 'internal') addLink(link)
        if (badSmells.length > before) {
          diagnostics.push({
            sourceRef,
            code: 'unresolved_link',
            level: 'error',
            message: '正文链接需要人工处理',
          })
        }
      })
      if ([...linkMap.keys()].some((href) => !used.has(href))) {
        throw new DocumentImporterError('unsupported_markdown', '正文转换丢失内部链接')
      }
      assetKeys = [...localAssets.keys()]
      for (const [key, asset] of localAssets) assets.set(key, asset)
      value = body
    } catch (error) {
      if (!(error instanceof DocumentImporterError)) throw error
      // No valid Plate exists. Keep the original for review and prevent publishing.
      value = { blocked: true, markdown }
      blocked = true
      diagnostics.push({ sourceRef, code: error.code, level: 'error', message: '正文需要人工处理' })
    }
    dataset.contents.push(
      await storeContent(
        store,
        instanceId,
        {
          contentKey: sourceRef,
          identity: 'unresolved',
          title: document.title,
          sourceDigest: sha256(markdown),
          links: targets,
          assetKeys,
        },
        value,
        blocked || assetKeys.length > 0,
      ),
    )
    if (page.draft)
      diagnostics.push({
        code: 'draft_page',
        level: 'warning',
        sourceRef,
        message: '来源标记为草稿',
      })
  }
  dataset.assets = [...assets.values()]
  return dataset
}
