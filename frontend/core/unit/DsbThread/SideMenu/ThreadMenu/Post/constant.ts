import { DSB_POST_ROUTE, DSB_ROUTE } from '~/const/route'

import type { TThreadMenuConfig } from '../spec'

export const POST_MENU_ITEMS = [
  {
    icon: 'content',
    title: 'dsb.menu.post.content',
    slug: DSB_POST_ROUTE.CONTENT,
    path: DSB_POST_ROUTE.CONTENT,
  },
  {
    icon: 'trash',
    title: 'dsb.menu.post.trash',
    slug: DSB_POST_ROUTE.TRASH,
    path: DSB_POST_ROUTE.TRASH,
  },
] as const

export const POST_MENU_CONFIG = {
  baseRoute: DSB_ROUTE.POST,
  defaultSlug: DSB_POST_ROUTE.CONTENT,
  entryPath: `${DSB_ROUTE.POST}/${DSB_POST_ROUTE.CONTENT}`,
  entrySlug: DSB_POST_ROUTE.CONTENT,
  items: POST_MENU_ITEMS,
  scope: 'post',
} satisfies TThreadMenuConfig
