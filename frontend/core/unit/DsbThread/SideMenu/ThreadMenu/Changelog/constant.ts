import { DSB_CHANGELOG_ROUTE, DSB_ROUTE } from '~/const/route'

import type { TThreadMenuConfig } from '../spec'

export const CHANGELOG_MENU_ITEMS = [
  {
    icon: 'content',
    title: 'dsb.menu.changelog.content',
    slug: DSB_CHANGELOG_ROUTE.CONTENT,
    path: DSB_CHANGELOG_ROUTE.CONTENT,
  },
  { icon: 'trash', title: 'dsb.menu.changelog.trash', slug: 'trash', path: 'trash' },
] as const

export const CHANGELOG_MENU_CONFIG = {
  baseRoute: DSB_ROUTE.CHANGELOG,
  defaultSlug: DSB_CHANGELOG_ROUTE.CONTENT,
  entryPath: `${DSB_ROUTE.CHANGELOG}/${DSB_CHANGELOG_ROUTE.CONTENT}`,
  entrySlug: DSB_CHANGELOG_ROUTE.CONTENT,
  items: CHANGELOG_MENU_ITEMS,
  scope: 'changelog',
} satisfies TThreadMenuConfig
