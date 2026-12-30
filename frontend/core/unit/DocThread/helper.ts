import type { TDocPublicTree, TDocPublicTreeNavigationNode } from '~/spec'

/** 保留根路径，仅去除一处尾部斜线，用于 Docs 路径比较。 */
export const normalizePath = (path?: string | null): string => {
  if (!path) return ''
  if (path === '/') return path

  return path.endsWith('/') ? path.slice(0, -1) : path
}

/** 仅为未指定目标集合的站内文档链接补充当前集合。 */
export const collectionHref = (href: string, slug?: string): string => {
  if (!slug || !/^\/(?:[^/?#]+\/)?doc(?:[/?#]|$)/.test(href)) return href
  const [path, hash = ''] = href.split(/(?=#)/, 2)
  const queryStart = path.indexOf('?')
  const pathname = queryStart < 0 ? path : path.slice(0, queryStart)
  const search = new URLSearchParams(queryStart < 0 ? '' : path.slice(queryStart + 1))
  if (search.has('collection')) return href
  search.set('collection', slug)
  return `${pathname}?${search}${hash}`
}

/** 检查目标文档是否位于当前集合的公开目录。 */
export const hasDoc = (tree: TDocPublicTree, docId: string | number): boolean => {
  const contains = (nodes: readonly TDocPublicTreeNavigationNode[]): boolean =>
    nodes.some(
      (node) => node.docId === String(docId) || ('pages' in node && contains(node.pages ?? [])),
    )

  return tree.tabs.some((tab) => contains(tab.groups) || contains(tab.pins))
}

/** Resolve only an unambiguous public page in the selected collection. */
export function publicNodePath(tree: TDocPublicTree, community: string, nodeId: string) {
  let found: TDocPublicTreeNavigationNode | undefined
  const visit = (nodes: readonly TDocPublicTreeNavigationNode[]): boolean => {
    for (const node of nodes) {
      if (node.id === nodeId) {
        if (found || node.type.toLowerCase() !== 'page' || !node.docId) return false
        found = node
      }
      if ('pages' in node && !visit(node.pages ?? [])) return false
    }
    return true
  }

  if (!nodeId || !tree.tabs.every((tab) => visit(tab.groups))) return null
  return publicPagePath(found, community, nodeId)
}

/** Validate the authorized page returned for this exact stable node. */
export function publicPagePath(
  page: Pick<TDocPublicTreeNavigationNode, 'id' | 'type' | 'docId' | 'href'> | null | undefined,
  community: string,
  nodeId: string,
) {
  if (!page || page.id !== nodeId || page.type.toLowerCase() !== 'page' || !page.docId) return null
  const href = page.href
  const prefix = `/${community}/doc/`
  if (!href?.startsWith(prefix)) return null
  const suffix = href.slice(prefix.length)
  if (!/^[1-9][0-9]*\/[^/?#\\]+$/.test(suffix)) return null
  const slug = suffix.split('/')[1]
  if (slug === '.' || slug === '..' || /%2e/i.test(slug)) return null
  return `/doc/${suffix}`
}
