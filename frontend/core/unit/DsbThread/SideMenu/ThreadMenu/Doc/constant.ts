import { DSB_DOC_ROUTE, DSB_ROUTE } from '~/const/route'

import type { TThreadMenuConfig } from '../spec'

export const DOC_MENU_ITEMS = [
  {
    icon: 'cover',
    title: 'dsb.menu.doc.cover',
    slug: DSB_DOC_ROUTE.COVER,
    path: DSB_DOC_ROUTE.COVER,
  },
  {
    icon: 'editor',
    title: 'dsb.menu.doc.editor',
    slug: DSB_DOC_ROUTE.EDITOR,
    path: DSB_DOC_ROUTE.EDITOR,
  },
  { icon: 'faq', title: 'dsb.menu.doc.faq', slug: DSB_DOC_ROUTE.FAQ, path: DSB_DOC_ROUTE.FAQ },
  {
    icon: 'import',
    title: 'dsb.menu.doc.import',
    slug: DSB_DOC_ROUTE.IMPORT,
    path: DSB_DOC_ROUTE.IMPORT,
  },
] as const

export const DOC_MENU_CONFIG = {
  baseRoute: DSB_ROUTE.DOC,
  defaultSlug: DSB_DOC_ROUTE.EDITOR,
  entryPath: `${DSB_ROUTE.DOC}/${DSB_DOC_ROUTE.EDITOR}`,
  entrySlug: DSB_DOC_ROUTE.EDITOR,
  items: DOC_MENU_ITEMS,
  scope: 'doc',
} satisfies TThreadMenuConfig
