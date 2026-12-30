/**
 * 维护来源路径与路由的对应关系，供侧栏和正文解析共享。
 * 来源文档与导航项 -> 路由匹配 -> 页面、链接或分组
 */
import path from 'node:path'

import type { TBadSmell } from '../../../core/contracts'
import { routeFromSourcePath, type TDocumentMetadata } from '../analyzer/documentFile'
import { linkNode, pageNode, sectionNode } from '../analyzer/helpers'
import { ContractError, type TSourceNode, type TSourcePage } from '../contracts'
import { validAnchor } from '../linkAnchor'
import { externalLink, localPath } from './paths'

export type TGitHubLink = {
  sourceRef: string
  href: string
  target?: string
  anchor?: string
  type: 'internal' | 'external' | 'unresolved'
}

/** 所有框架共用目标定位、标题、可见性和诊断规则。 */
export class Navigation {
  readonly badSmells: TBadSmell[] = []
  readonly excluded = new Map<string, string>()
  readonly listed = new Set<string>()
  readonly navigationLinks = new Map<string, { target: string; anchor: string }>()
  readonly paths = new Map<string, string>()
  readonly routes = new Map<string, string>()

  constructor(
    readonly root: string,
    readonly documents: ReadonlyMap<string, TDocumentMetadata>,
  ) {
    for (const [file, document] of documents) {
      const relative = path.posix.relative(root, file)
      this.paths.set(relative, file)
      const route = routeFromSourcePath(file, root)
      this.index(route, file)
      if (document.route !== route) this.index(document.route, file)
    }
  }

  private index(route: string, file: string) {
    const key = localPath('.', route)
    if (this.routes.has(key) && this.routes.get(key) !== file) {
      this.warn('ambiguous_route', file, route, 'error')
      this.routes.set(key, '')
    } else this.routes.set(key, file)
  }

  warn(code: string, sourceRef: string, message: string, level: TBadSmell['level'] = 'warning') {
    if (this.badSmells.length >= 1000)
      throw new ContractError('diagnostics', 'too many diagnostics')
    this.badSmells.push({ code, level, sourceRef, message: message.slice(0, 4096) })
  }

  resolve(href: string, base = '.'): string | undefined {
    const relative = localPath(base, href)
    if (relative.endsWith('.html')) {
      const route = relative.slice(0, -5).replace(/(^|\/)index$/, '')
      return this.routes.get(route.replace(/\/$/, '') || '.')
    }
    return (
      this.paths.get(relative) ??
      this.routes.get(relative) ??
      this.paths.get(relative + '.md') ??
      this.paths.get(relative + '.mdx')
    )
  }

  page(file: string, title?: string): TSourcePage | undefined {
    if (this.excluded.has(file)) return
    const document = this.documents.get(file)
    if (!document) return
    if (this.listed.has(file)) {
      this.warn('duplicate_navigation', file, '同一正文有多个导航位置，需要确认')
      return
    }
    this.listed.add(file)
    return pageNode(document, title)
  }

  item(href: string, title?: string, base = '.', source = this.root): TSourceNode[] {
    if (externalLink(href)) return [linkNode(title || href, href)]
    const [route, anchor] = href.split('#', 2)
    if (href.includes('#') && !validAnchor(href.slice(href.indexOf('#') + 1))) {
      this.warn('invalid_anchor', source, href, 'error')
      return []
    }
    if (!route) {
      this.warn('missing_navigation_target', source, href || '缺少导航目标', 'error')
      return []
    }
    const file = this.resolve(route, base)
    if (file && this.excluded.has(file)) return []
    if (!file) {
      this.warn('missing_navigation_target', source, href, 'error')
      return []
    }
    if (anchor) {
      const node = linkNode(title || href, href)
      node.sourceId = 'link:' + file + '#' + anchor
      if (this.navigationLinks.has(node.sourceId)) {
        this.warn('duplicate_navigation', source, href, 'error')
        return []
      }
      this.navigationLinks.set(node.sourceId, { target: file, anchor })
      return [node]
    }
    const page = this.page(file, title)
    return page ? [page] : []
  }

  section(key: string, title: string, children: TSourceNode[]): TSourceNode[] {
    return children.length ? [sectionNode(key, title, children)] : []
  }
}
