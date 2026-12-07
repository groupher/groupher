import type {
  TDoc,
  TDocPublicTreeGroup,
  TDocPublicTreeItem,
  TDocPublicTreeNavigationNode,
} from '~/spec'

import { normalizePath } from '../../helper'

const itemMatchesDoc = (item: TDocPublicTreeItem, doc: TDoc, pathname?: string | null): boolean => {
  if (item.docId && doc.id && String(item.docId) === String(doc.id)) return true
  if (item.href && pathname && normalizePath(item.href) === normalizePath(pathname)) return true

  return false
}

/** Runs the find current group operation at the frontend shared boundary. */
export const findCurrentGroup = (
  nodes: readonly TDocPublicTreeNavigationNode[],
  doc: TDoc,
  pathname?: string | null,
): TDocPublicTreeGroup | null => {
  for (const node of nodes) {
    if (String(node.type).toLowerCase() !== 'group') continue
    const group = node as TDocPublicTreeGroup
    const pages = group.pages ?? []
    if (pages.some((item) => itemMatchesDoc(item, doc, pathname))) return group
    const nested = findCurrentGroup(pages, doc, pathname)
    if (nested) return nested
  }

  return null
}
