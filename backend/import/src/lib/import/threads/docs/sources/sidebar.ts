/**
 * 将静态侧栏配置展开为有序的页面和分组。
 * 侧栏配置 -> 递归解析与页面定位 -> 导航节点
 */
import path from 'node:path'

import { asRecord } from '../analyzer/helpers'
import { ContractError, type TSourceNode } from '../contracts'
import type { Navigation } from './navigation'
import { externalLink, localPath } from './paths'

/** 侧栏的分类、链接和自动目录统一落入 SourceTree。 */
export async function sidebarNavigation(
  nav: Navigation,
  raw: unknown,
  configPath: string,
): Promise<TSourceNode[]> {
  const walk = async (
    items: unknown,
    parent: string,
    base: string,
    depth: number,
  ): Promise<TSourceNode[]> => {
    if (depth > 32) throw new ContractError(configPath, 'navigation exceeds depth 32')
    const result: TSourceNode[] = []
    for (const entry of Array.isArray(items) ? items : []) {
      if (typeof entry === 'string') {
        result.push(...nav.item(entry, undefined, base, configPath))
        continue
      }
      const item = asRecord(entry)
      if (!item) {
        nav.warn('unsupported_dynamic_config', configPath, '无法静态解析侧栏项')
        continue
      }
      const label = String(item.label ?? item.text ?? '')
      const group = parent + '/' + label
      const auto = asRecord(item.autogenerate)?.directory ?? item.dirName
      if (typeof auto === 'string') {
        const directory = localPath(base, auto)
        const files = [...nav.paths].filter(
          ([name]) => directory === '.' || name.startsWith(directory + '/'),
        )
        const order = (file: string) => {
          const data = nav.documents.get(file)!.frontmatter
          return Number(asRecord(data.sidebar)?.order ?? data.sidebar_position ?? 0)
        }
        files.sort(
          ([left, a], [right, b]) => order(a) - order(b) || left.localeCompare(right, 'en'),
        )
        const children = files.flatMap(([, file]) => {
          const page = nav.page(file)
          return page ? [page] : []
        })
        if (!children.length) nav.warn('missing_navigation_target', configPath, directory, 'error')
        result.push(...(label ? nav.section(group, label, children) : children))
        continue
      }
      if (Array.isArray(item.items)) {
        const nestedBase = typeof item.base === 'string' ? localPath(base, item.base) : base
        const nested = await walk(item.items, group, nestedBase, depth + 1)
        const link = asRecord(item.link)
        if (link?.type === 'doc' && typeof link.id === 'string') {
          nested.unshift(...nav.item(link.id, undefined, base, configPath))
        }
        result.push(...nav.section(group, label || 'Docs', nested))
        continue
      }
      const target = item.link ?? item.href ?? item.id ?? item.slug
      if (typeof target === 'string') {
        result.push(...nav.item(target || '/', label, base, configPath))
        continue
      }
      for (const [title, value] of Object.entries(item)) {
        if (Array.isArray(value)) {
          result.push(
            ...nav.section(
              parent + '/' + title,
              title,
              await walk(value, parent + '/' + title, base, depth + 1),
            ),
          )
        } else if (typeof value === 'string') {
          if (externalLink(value)) {
            result.push(...nav.item(value, title, base, configPath))
            continue
          }
          if (value.includes('#')) {
            result.push(...nav.item(value, title, base, configPath))
            continue
          }
          const directory = localPath(base, value)
          const index = path.posix.join(nav.root, directory, 'README.md')
          if (value.endsWith('/') && nav.documents.has(index)) {
            const body = nav.documents.get(index)!.body
            const files = Array.from(
              body.matchAll(/^\s*[-*]\s+\[[^\]]+\]\(([^)]+\.md)\)/gm),
              (match) => match[1],
            )
            const children = await walk(files, parent + '/' + title, directory, depth + 1)
            const page = nav.page(index)
            if (page) children.unshift(page)
            result.push(...nav.section(parent + '/' + title, title, children))
          } else result.push(...nav.item(value, title, base, configPath))
        } else nav.warn('unsupported_navigation', configPath, title)
      }
    }
    return result
  }

  if (Array.isArray(raw)) return walk(raw, 'sidebar', '.', 1)
  const sidebar = asRecord(raw)
  if (!sidebar) return []
  const nodes: TSourceNode[] = []
  const declarations = new Set<string>()
  for (const [key, value] of Object.entries(sidebar)) {
    const base = key.startsWith('/') ? localPath('.', key) : '.'
    const items = asRecord(value)?.items ?? value
    if (key.startsWith('/') && Array.isArray(items)) {
      const declaration = JSON.stringify(items)
      if (declarations.has(declaration)) continue
      declarations.add(declaration)
    }
    const children = await walk(Array.isArray(items) ? items : [items], 'sidebar:' + key, base, 1)
    if (key.startsWith('/') && !children.length)
      nav.warn('unsupported_dynamic_config', configPath, key)
    if (
      key.startsWith('/') &&
      Array.isArray(items) &&
      items.some((item) => asRecord(item)?.items)
    ) {
      nodes.push(...children)
    } else nodes.push(...nav.section('sidebar:' + key, key, children))
  }
  return nodes
}
