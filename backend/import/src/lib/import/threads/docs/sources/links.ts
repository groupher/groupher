/**
 * 分析已选正文中的链接和图片，记录无法确定的目标。
 * Markdown 与导航索引 -> 引用定位 -> 链接、图片和解析函数
 */
import path from 'node:path'

import { fromMarkdown } from 'mdast-util-from-markdown'
import { mdxFromMarkdown } from 'mdast-util-mdx'
import { toString } from 'mdast-util-to-string'
import { mdxjs } from 'micromark-extension-mdxjs'

import { ContractError } from '../contracts'
import { validAnchor } from '../linkAnchor'
import type { Navigation, TGitHubLink } from './navigation'
import { externalLink, localPath } from './paths'

type TNode = {
  type: string
  name?: string | null
  identifier?: string
  url?: string
  value?: string
  children?: TNode[]
}

function staticHeading(node: TNode, framework: string): boolean {
  if (
    framework === 'rspress' &&
    node.type === 'mdxJsxTextElement' &&
    node.name === 'RsbuildDocBadge' &&
    !node.children?.length
  )
    return true
  if (node.type === 'mdxTextExpression' || node.type === 'mdxFlowExpression') return false
  if (
    node.type === 'mdxJsxTextElement' &&
    node.name &&
    !['span', 'em', 'strong', 'code'].includes(node.name)
  ) {
    return false
  }
  return node.children?.every((child) => staticHeading(child, framework)) ?? true
}

function references(body: string, framework: string, file: string) {
  const definitions = new Map<string, string>()
  const links: TNode[] = []
  const anchors = new Map<string, number>()
  const visit = (node: TNode, depth = 0, explicitHeading = false) => {
    if (depth > 128) throw new ContractError('links', 'document exceeds nesting limit')
    if (node.type === 'heading') {
      const title = toString(node, { includeHtml: false })
      const explicit =
        framework === 'fumadocs'
          ? title.match(/\s+\[#([^\]]+)\]\s*$/)
          : title.match(/\s+\{#([^}]+)\}\s*$/)
      if (!explicit && !staticHeading(node, framework)) return
      explicitHeading = Boolean(explicit)
      const anchor =
        explicit?.[1] ??
        title
          .trim()
          .toLowerCase()
          .replace(
            /\//g,
            ['mkdocs', 'docusaurus', 'rspress', 'fumadocs'].includes(framework) ? '' : '-',
          )
          .replace(/[^\p{L}\p{N}_\s-]/gu, '')
          .replace(/\s/g, '-')
      if (anchor) anchors.set(anchor, (anchors.get(anchor) ?? 0) + 1)
    }
    // 显式标题锚点已登记，子节点仍需遍历以提取正文链接。
    if (!explicitHeading && node.type === 'text' && node.value && framework === 'mkdocs') {
      for (const match of node.value.matchAll(/\{\s*#([a-zA-Z0-9_-]+)\s*\}/g)) {
        anchors.set(match[1], (anchors.get(match[1]) ?? 0) + 1)
      }
    }
    if (node.type === 'definition' && node.identifier && node.url) {
      if (!definitions.has(node.identifier)) definitions.set(node.identifier, node.url)
    }
    if (['link', 'linkReference', 'image', 'imageReference'].includes(node.type)) links.push(node)
    node.children?.forEach((child) => visit(child, depth + 1, explicitHeading))
  }
  let tree
  try {
    tree = /\.mdx$/i.test(file)
      ? fromMarkdown(body, { extensions: [mdxjs()], mdastExtensions: [mdxFromMarkdown()] })
      : fromMarkdown(body)
  } catch {
    // 站点扩展语法可能无法解析，正文转换阶段保留相应诊断。
    tree = fromMarkdown(body)
  }
  visit(tree)
  return {
    anchors,
    links: links.map((item) => ({
      href: item.url ?? definitions.get(item.identifier!) ?? '',
      image: item.type.startsWith('image'),
    })),
  }
}

export type TGitHubImage = { sourceRef: string; href: string; target: string }

/** 扫描选中页面的正文，返回链接、图片和正文链接解析函数，无法定位的引用写入导航诊断。代码块不参与解析。 */
export function bodyLinks(nav: Navigation, framework: string, files: ReadonlySet<string>) {
  const images: TGitHubImage[] = []
  const links: TGitHubLink[] = []
  let count = 0
  const parsed = new Map(
    [...nav.listed].map((file) => [
      file,
      references(nav.documents.get(file)!.body, framework, file),
    ]),
  )
  const checkAnchor = (sourceRef: string, target: string, anchor: string) => {
    let name = anchor
    try {
      name = decodeURIComponent(anchor)
    } catch {
      nav.warn('invalid_anchor', sourceRef, target + '#' + anchor, 'error')
      return false
    }
    const anchors = parsed.get(target)?.anchors
    const matches = anchors?.get(anchor) ?? anchors?.get(name) ?? 0
    if (matches === 1) return true
    nav.warn(
      matches ? 'ambiguous_anchor' : 'unresolved_anchor',
      sourceRef,
      target + '#' + anchor,
      'error',
    )
    return false
  }
  for (const [sourceRef, { target, anchor }] of nav.navigationLinks) {
    if (nav.listed.has(target) && !checkAnchor(sourceRef, target, anchor)) {
      nav.navigationLinks.delete(sourceRef)
    }
  }
  function resolveBodyLink(sourceRef: string, href: string) {
    const base = path.posix.dirname(path.posix.relative(nav.root, sourceRef))
    if (externalLink(href)) {
      links.push({ sourceRef, href, type: 'external' })
      return
    }
    const [url, anchor] = href.split('#', 2)
    if (href.includes('#') && !validAnchor(href.slice(href.indexOf('#') + 1))) {
      nav.warn('invalid_anchor', sourceRef, href, 'error')
      links.push({ sourceRef, href, type: 'unresolved' })
      return
    }
    if (!href) {
      nav.warn('unresolved_link', sourceRef, '缺少链接目标', 'error')
      links.push({ sourceRef, href, type: 'unresolved' })
      return
    }
    if (/^mailto:/i.test(url)) {
      nav.warn('unresolved_link', sourceRef, '不支持邮件链接', 'error')
      links.push({ sourceRef, href, type: 'unresolved' })
      return
    }
    if (url.includes('?')) {
      nav.warn('unresolved_link', sourceRef, href, 'error')
      links.push({ sourceRef, href, type: 'unresolved', anchor })
      return
    }
    if (/\.ico$/i.test(url)) {
      const candidate = path.posix.join(nav.root, localPath(base, url))
      const code = files.has(candidate) ? 'unsupported_icon_link' : 'missing_icon_link'
      nav.warn(code, sourceRef, href, 'error')
      links.push({ sourceRef, href, type: 'unresolved', anchor })
      return
    }
    let route = url
    if (framework === 'fumadocs' || framework === 'docusaurus') {
      const canonical = route.replace(/^\/docs\//, '/')
      if (canonical !== route) {
        const exact = nav.resolve(route, base)
        const alias = nav.resolve(canonical, base)
        if (exact && alias && exact !== alias) {
          nav.warn('ambiguous_route', sourceRef, href, 'error')
          links.push({ sourceRef, href, type: 'unresolved', anchor })
          return
        }
        if (!exact) route = canonical
      }
    }
    const target = route ? nav.resolve(route, base) : sourceRef
    if (!target || !nav.listed.has(target)) {
      nav.warn('unresolved_link', sourceRef, href, 'error')
      links.push({ sourceRef, href, type: 'unresolved', anchor })
    } else if (anchor && !checkAnchor(sourceRef, target, anchor)) {
      links.push({ sourceRef, href, type: 'unresolved', anchor })
    } else links.push({ sourceRef, href, type: 'internal', target, anchor })
  }
  for (const sourceRef of nav.listed) {
    const base = path.posix.dirname(path.posix.relative(nav.root, sourceRef))
    for (const { href, image } of parsed.get(sourceRef)!.links) {
      if (++count > 20000) throw new ContractError('links', 'too many document references')
      if (image) {
        let target: string | undefined
        try {
          if (!externalLink(href) && !/[?#]/.test(href) && /\.png$/i.test(href)) {
            const resolved = localPath(base, href)
            const candidate = path.posix.join(nav.root, resolved)
            if (files.has(candidate)) target = candidate
          }
        } catch (error) {
          if (!(
            error instanceof ContractError ||
            error instanceof URIError ||
            error instanceof TypeError
          ))
            throw error
        }
        if (target) images.push({ sourceRef, href, target })
        else nav.warn('unresolved_asset', sourceRef, '图片缺少可验证的根内来源', 'error')
        continue
      }
      resolveBodyLink(sourceRef, href)
    }
  }
  return { links, images, resolveBodyLink }
}
