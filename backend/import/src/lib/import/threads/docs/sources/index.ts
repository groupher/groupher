/**
 * 在受信根内选择框架和导航解析方式，汇总正文引用与诊断。
 * 来源工作区 -> 导航和链接分析 -> GitHub Dataset 输入
 */
import path from 'node:path'

import { detectFramework, type TDocsFramework } from '../analyzer/detectFramework'
import { isDocumentWithinRoot, loadDocuments } from '../analyzer/documentFile'
import { asRecord, directoryTree, scopeNode } from '../analyzer/helpers'
import {
  ContractError,
  decodeSourceTree,
  type TSourceNode,
  type TSourceWorkspace,
} from '../contracts'
import { directoryNavigation } from './directories'
import { bodyLinks } from './links'
import { Navigation } from './navigation'
import { sourcePath } from './paths'
import { sidebarNavigation } from './sidebar'
import { staticConfig } from './static'

export type { TGitHubLink } from './navigation'
export type { TGitHubImage } from './links'

export type TGitHubNavigationOptions = {
  root?: string
  language?: string
}

const frameworkConfigs: Record<TDocsFramework, RegExp> = {
  vitepress: /(^|\/)\.vitepress\/config\.[cm]?[jt]s$/,
  rspress: /(^|\/)rspress\.config\.[cm]?[jt]s$/,
  docusaurus: /(^|\/)sidebars\.[cm]?[jt]s$/,
  mkdocs: /(^|\/)mkdocs\.ya?ml$/,
  starlight: /(^|\/)astro\.config\.[cm]?[jt]s$/,
  nextra: /(^|\/)(pages|app|content)\/_meta(?:\.global)?\.(?:json|[jt]sx?)$/,
  fumadocs: /(^|\/)content\/docs\/meta\.json$/,
}

function locate(workspace: TSourceWorkspace, root?: string) {
  const paths = workspace.files.map(({ path }) => sourcePath(path))
  if (new Set(paths).size !== paths.length)
    throw new ContractError('files', 'duplicate source paths')
  const detected = detectFramework(workspace)
  const matches = Object.entries(frameworkConfigs).flatMap(([key, pattern]) =>
    paths
      .filter((file) => pattern.test(file))
      .map((configPath) => ({ framework: key as TDocsFramework, configPath })),
  )
  if (root && !matches.some((item) => item.framework === 'fumadocs')) {
    const nestedMetadata = paths.find(
      (file) => file.startsWith(root + '/') && file.endsWith('/meta.json'),
    )
    if (
      nestedMetadata &&
      paths.some((file) => file.endsWith('source.ts') || file.endsWith('source.config.ts'))
    ) {
      matches.push({ framework: 'fumadocs', configPath: nestedMetadata })
    }
  }
  const candidates = matches.filter(({ framework, configPath }) => {
    const site = path.posix.dirname(configPath)
    if (!root || root === '.') return true
    return (
      site === '.' ||
      site === root ||
      root.startsWith(site + '/') ||
      site.startsWith(root + '/') ||
      (framework === 'docusaurus' && site === 'website') ||
      (framework === 'rspress' && site === path.posix.dirname(root)) ||
      (framework === 'vitepress' && site === '.vitepress')
    )
  })
  const chosen =
    candidates.length === 1
      ? candidates[0]
      : candidates.find(
          (item) => item.framework === detected && path.posix.dirname(item.configPath) === '.',
        )
  if (!chosen) throw new ContractError('framework', 'missing or ambiguous static configuration')
  return chosen
}

function contentRoot(
  framework: TDocsFramework,
  configPath: string,
  config: Record<string, unknown> | null,
) {
  const site = path.posix.dirname(configPath)
  if (framework === 'nextra' || framework === 'fumadocs') return site
  if (framework === 'vitepress') return path.posix.dirname(site)
  if (framework === 'starlight') return path.posix.join(site, 'src/content/docs')
  if (framework === 'docusaurus' && site === 'website') return 'docs'
  const value = framework === 'mkdocs' ? config?.docs_dir : config?.root
  const relative = typeof value === 'string' ? sourcePath(value) : 'docs'
  return path.posix.join(site, relative)
}

/** 仅通过调用方提供的只读 workspace 解析 GitHub 内容，不访问网络、文件系统或配置模块。 */
export async function parseGitHubNavigation(
  workspace: TSourceWorkspace,
  options: TGitHubNavigationOptions = {},
) {
  const { framework, configPath } = locate(workspace, options.root)
  const diagnostics = new Map<string, string>()
  const configPaths = new Set<string>()
  const decoded = new Map<string, unknown>()
  const files = new Set(workspace.files.map((file) => file.path))
  const read = async (file: string) => {
    if (decoded.has(file)) return decoded.get(file)
    if (!files.has(file)) throw new ContractError(file, 'configuration not in workspace')
    configPaths.add(file)
    const value = staticConfig(await workspace.readText(file), file, (message) =>
      diagnostics.set(file, message),
    )
    decoded.set(file, value)
    return value
  }
  const config = asRecord(await read(configPath))
  const root = options.root ?? contentRoot(framework, configPath, config)
  if (root !== '.') sourcePath(root)
  const language =
    options.language ??
    (framework === 'rspress' && typeof config?.lang === 'string' ? config.lang : undefined)
  if (language && !/^[a-zA-Z0-9-]+$/.test(language))
    throw new ContractError('language', 'invalid language')
  const selected = workspace.files.filter(({ path: file }) => isDocumentWithinRoot(file, root))
  if (selected.length > 5000) throw new ContractError('files', 'exceeds 5000 documents')
  const documents = await loadDocuments({ ...workspace, files: selected }, root)
  const nav = new Navigation(root, documents)
  const configs = new Set(
    [...files].filter((file) =>
      /(^|\/)(?:_meta(?:\.global)?|meta|_nav)\.(?:json|[jt]sx?)$/.test(file),
    ),
  )
  for (const [name, file] of nav.paths) {
    if (
      name.split('/').some((part) => part.startsWith('_')) ||
      (framework === 'docusaurus' && name.startsWith('components/')) ||
      (framework === 'rspress' && /^(?:[^/]+\/)?shared\//.test(name))
    ) {
      nav.excluded.set(file, 'shared_fragment')
    } else if (framework === 'rspress' && language && !name.startsWith(language + '/')) {
      nav.excluded.set(file, 'other_language')
    } else if (framework === 'fumadocs' && /\.(?:ja|zh(?:-TW)?|cn)\.mdx?$/.test(name)) {
      nav.excluded.set(file, 'other_language')
    } else if (
      framework === 'fumadocs' &&
      /^import\s+.+\s+from\s+['"]fumadocs-ui\/components\/api['"]/m.test(documents.get(file)!.body)
    ) {
      nav.excluded.set(file, 'generated_api')
      nav.warn('generated_api', file, 'API 页面依赖生成组件，需人工审核')
    } else if (
      framework === 'docusaurus' &&
      /^import\s+\w+\s+from\s+['"]@site\/src\/components\//m.test(documents.get(file)!.body)
    ) {
      nav.excluded.set(file, 'component_page')
      nav.warn('unsupported_component', file, '正文依赖站点组件，需人工审核')
    } else if (framework === 'docusaurus') {
      const doc = documents.get(file)!
      const id = doc.frontmatter.id
      if (typeof id === 'string') {
        const relative = path.posix.join(path.posix.dirname(name), sourcePath(id))
        doc.route = typeof doc.frontmatter.slug === 'string' ? doc.route : '/' + relative
        nav.routes.set(relative, file)
      }
    }
  }
  if (framework === 'rspress' && language) {
    for (const [name, file] of nav.paths) {
      if (name.startsWith(language + '/')) {
        const route = name.slice(language.length + 1).replace(/\.mdx?$/, '')
        nav.routes.set(route, file)
        if (route.endsWith('/index')) nav.routes.set(route.slice(0, -6), file)
      }
    }
  }
  let nodes: TSourceNode[]
  if (
    framework === 'nextra' ||
    framework === 'fumadocs' ||
    (framework === 'rspress' && [...configs].some((file) => file.startsWith(root + '/')))
  ) {
    nodes = await directoryNavigation(nav, framework, configs, read, language)
  } else {
    const integrations = Array.isArray(config?.integrations) ? config.integrations : []
    const sidebar =
      framework === 'mkdocs'
        ? config?.nav
        : framework === 'docusaurus'
          ? config
          : framework === 'starlight'
            ? integrations.map(asRecord).find((item) => item?.sidebar)?.sidebar
            : (asRecord(config?.themeConfig)?.sidebar ?? config?.sidebar)
    if (!sidebar && framework === 'mkdocs') {
      nodes = directoryTree(
        root,
        new Map([...documents].filter(([file]) => !nav.excluded.has(file))),
      )
      for (const file of documents.keys()) if (!nav.excluded.has(file)) nav.listed.add(file)
    } else {
      nodes = await sidebarNavigation(nav, sidebar, configPath)
    }
  }
  for (const [file, message] of diagnostics) nav.warn('unsupported_dynamic_config', file, message)
  for (const file of documents.keys()) {
    if (!nav.listed.has(file) && !nav.excluded.has(file)) nav.excluded.set(file, 'unlisted')
  }
  for (const [sourceRef, { target }] of nav.navigationLinks) {
    if (!nav.listed.has(target)) nav.warn('missing_navigation_target', sourceRef, target, 'error')
  }
  if (!nodes.length) nav.warn('empty_navigation', configPath, '没有可确认的静态导航', 'error')
  const tree = decodeSourceTree({
    schemaVersion: 2,
    source: { framework, root, configPaths: [...configPaths].sort() },
    navigation: nodes.length ? [scopeNode('docs:' + root, 'Docs', '/', nodes)] : [],
  })
  return {
    tree,
    excluded: [...nav.excluded].map(([sourceRef, reason]) => ({ sourceRef, reason })),
    ...bodyLinks(nav, framework, files),
    navigationLinks: nav.navigationLinks,
    badSmells: nav.badSmells,
  }
}
