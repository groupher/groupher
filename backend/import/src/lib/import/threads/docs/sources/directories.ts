/**
 * 依据目录结构和框架配置决定导航层级与顺序。
 * 目录和配置 -> 子项排序与筛选 -> 导航节点
 */
import path from 'node:path'

import { asRecord } from '../analyzer/helpers'
import { ContractError, type TSourceNode } from '../contracts'
import type { Navigation } from './navigation'
import { localPath } from './paths'

type TRead = (path: string) => Promise<unknown>
type TDirectoryFramework = 'nextra' | 'rspress' | 'fumadocs'

/** 目录清单中的顺序优先于文件系统顺序。省略符只展开本层尚未列出的条目。 */
export async function directoryNavigation(
  nav: Navigation,
  framework: TDirectoryFramework,
  configs: Set<string>,
  read: TRead,
  language?: string,
): Promise<TSourceNode[]> {
  const root = framework === 'rspress' && language ? language : '.'
  const prefix = (directory: string) => (directory === '.' ? '' : directory + '/')
  const dirs = new Set<string>()
  for (const file of nav.paths.keys()) {
    let dir = path.posix.dirname(file)
    while (dir !== '.') {
      dirs.add(dir)
      dir = path.posix.dirname(dir)
    }
  }

  const visit = async (
    directory: string,
    depth: number,
    inline?: unknown,
  ): Promise<TSourceNode[]> => {
    if (depth > 32) throw new ContractError(directory, 'navigation exceeds depth 32')
    const dir = path.posix.join(nav.root, directory)
    const filename = framework === 'fumadocs' ? 'meta' : '_meta'
    const config = [...configs].find(
      (file) =>
        path.posix.dirname(file) === dir && path.posix.basename(file).split('.')[0] === filename,
    )
    if (framework === 'fumadocs' && directory === '.' && !config) {
      nav.warn(
        'uncertain_navigation_order',
        dir,
        '缺少根级导航声明，分组顺序按目录名推定，需人工确认',
      )
    }
    const data = inline ?? (config ? await read(config) : undefined)
    const meta = asRecord(data)
    const items =
      framework === 'nextra'
        ? Object.entries(meta ?? {})
        : Array.isArray(data)
          ? data
          : Array.isArray(meta?.pages)
            ? meta.pages
            : []
    const children: TSourceNode[] = []
    const names = new Set<string>()
    for (const file of nav.paths.keys()) {
      if (path.posix.dirname(file) === directory && !nav.excluded.has(nav.paths.get(file)!)) {
        names.add(path.posix.basename(file).replace(/\.mdx?$/, ''))
      }
    }
    for (const dir of dirs) {
      if (path.posix.dirname(dir) === directory) names.add(path.posix.basename(dir))
    }
    const entries = items.length || (framework === 'nextra' && data) ? items : ['...']
    const explicit = new Set(
      entries.map((entry) => {
        const key = Array.isArray(entry) ? entry[0] : (asRecord(entry)?.name ?? entry)
        return typeof key === 'string' && key.startsWith('...') ? key.slice(3) : key
      }),
    )
    if (framework === 'fumadocs') {
      const index =
        typeof meta?.pagesIndex === 'string'
          ? meta.pagesIndex
          : directory !== '.' && meta?.root !== true
            ? 'index'
            : undefined
      if (index && names.has(index) && !explicit.has(index) && !explicit.has('!' + index)) {
        children.push(...nav.item(index, undefined, directory, config))
        explicit.add(index)
      }
      for (const entry of entries) {
        if (typeof entry !== 'string' || !entry.startsWith('!')) continue
        const target = entry.slice(1)
        const excluded = localPath(directory, target)
        if (!target || target.startsWith('/') || target.split('/').includes('..')) {
          throw new ContractError(dir, 'invalid excluded entry')
        }
        explicit.add(target)
        for (const [file, full] of nav.paths) {
          if (file.startsWith(excluded + '/') || file.replace(/\.mdx?$/, '') === excluded) {
            nav.excluded.set(full, 'hidden')
          }
        }
      }
    }
    let heading: string | undefined
    let group: TSourceNode[] = []
    const flush = () => {
      if (heading) children.push(...nav.section('section:' + dir + ':' + heading, heading, group))
      group = []
    }
    const append = (nodes: TSourceNode[]) => (heading ? group : children).push(...nodes)
    for (const entry of entries) {
      const item = Array.isArray(entry) ? asRecord(entry[1]) : asRecord(entry)
      const name = Array.isArray(entry) ? entry[0] : (item?.name ?? entry)
      const title =
        Array.isArray(entry) && typeof entry[1] === 'string'
          ? entry[1]
          : (item?.title ?? item?.label)
      if (item?.display === 'hidden' || item?.type === 'menu') {
        const hidden = prefix(directory) + name
        for (const [file, full] of nav.paths) {
          if (file.startsWith(hidden + '/') || file.replace(/\.mdx?$/, '') === hidden) {
            nav.excluded.set(full, 'hidden')
          }
        }
        continue
      }
      if (item?.type === 'separator') continue
      if (typeof item?.href === 'string') {
        append(nav.item(item.href, String(title || name), directory, config))
        continue
      }
      if (
        item?.type === 'section-header' ||
        (typeof name === 'string' && /^---.+---$/.test(name))
      ) {
        flush()
        heading = String(title ?? name).replace(/^---|---$/g, '')
        continue
      }
      if (typeof name !== 'string') {
        nav.warn('unsupported_dynamic_config', config ?? dir, '无法确定目录项')
        continue
      }
      const link = name.match(/^\[([^\]]+)\]\(([^)]+)\)$/)
      if (link) {
        append(nav.item(link[2], link[1], directory, config))
        continue
      }
      if (framework === 'fumadocs' && name.startsWith('!')) continue
      const spread = framework === 'fumadocs' && name.startsWith('...') && name.length > 3
      const reverse = framework === 'fumadocs' && name === 'z...a'
      const compare = (a: string, b: string) => {
        if (a === 'index') return -1
        if (b === 'index') return 1
        const byFolder =
          framework === 'fumadocs'
            ? Number(dirs.has(prefix(directory) + a)) - Number(dirs.has(prefix(directory) + b))
            : 0
        return (reverse ? -1 : 1) * (byFolder || a.localeCompare(b, 'en'))
      }
      const targets =
        name === '...' || reverse
          ? [...names].filter((key) => !explicit.has(key)).sort(compare)
          : [spread ? name.slice(3) : name]
      if (
        framework === 'fumadocs' &&
        (name === '...' || reverse) &&
        targets.some((key) => dirs.has(prefix(directory) + key)) &&
        targets.some((key) => !dirs.has(prefix(directory) + key))
      ) {
        nav.warn(
          'uncertain_navigation_order',
          config ?? dir,
          '省略符同时展开文件和目录，需确认框架实际排序',
        )
      }
      for (const target of targets) {
        const child = localPath(directory, target)
        if (target.split('/').includes('..') || target.startsWith('/') || child === directory) {
          throw new ContractError(dir, 'invalid directory entry')
        }
        if (dirs.has(child)) {
          const nested = await visit(child, depth + 1, item?.items)
          if (spread) append(nested)
          else append(nav.section('directory:' + child, String(title || target), nested))
        } else
          append(nav.item(target, typeof title === 'string' ? title : undefined, directory, config))
      }
    }
    flush()
    return children
  }

  const top = path.posix.join(nav.root, root)
  const navFile = path.posix.join(top, '_nav.json')
  if (framework !== 'rspress' || !configs.has(navFile)) return visit(root, 1)
  const entries = await read(navFile)
  const nodes: TSourceNode[] = []
  for (const entry of Array.isArray(entries) ? entries : []) {
    const item = asRecord(entry)
    if (typeof item?.link !== 'string') {
      nav.warn('unsupported_navigation', navFile, '未展开菜单或版本选择')
      continue
    }
    const directory = localPath(root, item.link.replace(/^\//, ''))
      .split('/')
      .slice(0, root === '.' ? 1 : 2)
      .join('/')
    if (!dirs.has(directory)) {
      nodes.push(...nav.item(item.link, String(item.text), root, navFile))
      continue
    }
    nodes.push(
      ...nav.section('directory:' + directory, String(item.text), await visit(directory, 1)),
    )
  }
  return nodes
}
