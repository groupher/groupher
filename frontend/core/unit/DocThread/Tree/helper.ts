import { DEFAULT_GROUP_MARKER, DEFAULT_LINK_MARKER, DEFAULT_PAGE_MARKER } from '~/const/marker'
import type {
  TDocPublicTreeGroup,
  TDocPublicTreeItem,
  TDocPublicTreeNavigationNode,
  TMarkerValue,
} from '~/spec'

/** Normalizes node type into the canonical frontend shared shape. */
export const normalizeNodeType = (type?: string | null): string => (type || '').toLowerCase()

/** Runs the collect group ids operation at the frontend shared boundary. */
export const collectGroupIds = (
  nodes: readonly TDocPublicTreeNavigationNode[],
): readonly string[] => {
  const groupIds: string[] = []

  const visit = (items: readonly TDocPublicTreeNavigationNode[]) => {
    for (const node of items) {
      if (normalizeNodeType(node.type) !== 'group') continue

      const group = node as TDocPublicTreeGroup
      groupIds.push(group.id)
      if (group.pages) visit(group.pages)
    }
  }

  visit(nodes)
  return groupIds
}

/** Reports whether link node at the frontend shared boundary. */
export const isLinkNode = (item: TDocPublicTreeItem): boolean =>
  normalizeNodeType(item.type) === 'link'

/** Reports whether external href at the frontend shared boundary. */
export const isExternalHref = (href?: string | null): boolean => {
  if (!href) return false

  return /^(https?:)?\/\//.test(href) || href.startsWith('mailto:')
}

const normalizePath = (path?: string | null): string => {
  if (!path) return ''
  if (path === '/') return path

  return path.endsWith('/') ? path.slice(0, -1) : path
}

/** Reports whether active href at the frontend shared boundary. */
export const isActiveHref = (pathname: string | null, href?: string | null): boolean => {
  if (!pathname || !href || isExternalHref(href)) return false

  return normalizePath(pathname) === normalizePath(href)
}

/** Returns node href for the frontend shared workflow. */
export const getNodeHref = (item: TDocPublicTreeItem): string => item.href || '#'

/** Returns node marker for the frontend shared workflow. */
export const getNodeMarker = (item: TDocPublicTreeItem): TMarkerValue => {
  if (item.marker) return item.marker
  if (normalizeNodeType(item.type) === 'group') return DEFAULT_GROUP_MARKER
  if (isLinkNode(item)) return DEFAULT_LINK_MARKER

  return DEFAULT_PAGE_MARKER
}

/** Runs the filter tree nodes operation at the frontend shared boundary. */
export const filterTreeNodes = (
  nodes: readonly TDocPublicTreeNavigationNode[],
  query: string,
): readonly TDocPublicTreeNavigationNode[] => {
  const normalizedQuery = query.trim().toLowerCase()
  return normalizedQuery ? filterByTitle(nodes, normalizedQuery) : nodes
}

const filterByTitle = (
  nodes: readonly TDocPublicTreeNavigationNode[],
  query: string,
): TDocPublicTreeNavigationNode[] => {
  const filteredNodes: TDocPublicTreeNavigationNode[] = []

  for (const node of nodes) {
    const matched = (node.title || '').toLowerCase().includes(query)
    if (normalizeNodeType(node.type) !== 'group') {
      if (matched) filteredNodes.push(node)
      continue
    }

    const group = node as TDocPublicTreeGroup
    if (matched) {
      filteredNodes.push({ ...group, pages: group.pages })
      continue
    }

    const pages = filterByTitle(group.pages ?? [], query)
    if (pages.length > 0) filteredNodes.push({ ...group, pages })
  }

  return filteredNodes
}
