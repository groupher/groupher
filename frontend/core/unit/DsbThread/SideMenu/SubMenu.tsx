import * as Icon from '@groupher/icons/site'
import type { ReactNode } from 'react'

import useTrans from '~/hooks/useTrans'
import { dsbRoutes, Link, parseDsbPathname } from '~/platform'
import useCommunity from '~/stores/community/hooks'

import ActiveMark from './ActiveMark'
import { menuViewForPath, settingsTargetForView, workspaceFallbackHref } from './navigation'
import useSalon, { cn } from './salon/doc'
import type { TSubMenuItem, TSubMenuScope } from './spec'
import SubMenuBack from './SubMenuBack'
import useConfirmedWorkspaceLocation from './useConfirmedWorkspaceLocation'
import useWorkspaceMenuAccess from './useWorkspaceMenuAccess'
import WorkspaceMenuLink from './WorkspaceMenuLink'

type TProps = {
  activeSlug: string | null
  baseRoute: string
  defaultSlug: string
  items: readonly TSubMenuItem[]
  endSlots?: Readonly<Partial<Record<string, ReactNode>>>
  onCollapse: () => void
  returnTo: string | null
  scope: TSubMenuScope
}

export default function SubMenu({
  activeSlug: activeSlugProp,
  baseRoute,
  defaultSlug,
  endSlots,
  items,
  onCollapse,
  returnTo,
  scope,
}: TProps) {
  const { slug: community } = useCommunity()
  const { pathname, searchStr } = useConfirmedWorkspaceLocation()
  const meta = parseDsbPathname(pathname)
  const subTab = meta?.segments[1]
  const currentCommunity = meta?.community ?? community
  const { t } = useTrans()
  const s = useSalon()

  const activeSlug = activeSlugProp ?? (subTab === 'ticket' ? defaultSlug : subTab) ?? defaultSlug
  const fallbackBackHref = workspaceFallbackHref(currentCommunity, 'cms', searchStr)
  const settingsTarget = settingsTargetForView(menuViewForPath(pathname))
  const { canAccess } = useWorkspaceMenuAccess()

  return (
    <div className={s.wrapper}>
      <div className={s.header}>
        <SubMenuBack fallbackHref={fallbackBackHref} returnTo={returnTo} />
        <button
          type='button'
          className={s.collapseToggle}
          aria-label={t('dsb.aria.collapse_dashboard_submenu')}
          onClick={onCollapse}
        >
          <Icon.SidebarSimple className={s.collapseIcon} />
        </button>
      </div>

      <div className={s.menu}>
        {items
          .filter((item) => canAccess(`${baseRoute}/${item.path}`))
          .map((item) => {
            const isActive = item.slug === activeSlug
            const section = item.path ? `${baseRoute}/${item.path}` : baseRoute
            const route = dsbRoutes.section({
              community: currentCommunity,
              section,
            })
            const endSlot = endSlots?.[item.slug]

            return (
              <Link
                key={item.slug}
                route={route}
                navigation='router'
                className={cn(s.item, isActive && s.itemActive)}
                aria-current={isActive ? 'page' : undefined}
                preserveSearch
              >
                {isActive && (
                  <ActiveMark
                    scope={scope}
                    bgClassName={s.itemActiveBg}
                    barClassName={s.itemActiveBar}
                  />
                )}
                <span className={s.itemLabel}>{t(item.title)}</span>
                {endSlot !== undefined && endSlot !== null && (
                  <span className={s.itemEnd}>{endSlot}</span>
                )}
              </Link>
            )
          })}
      </div>
      {settingsTarget && canAccess(settingsTarget) && (
        <WorkspaceMenuLink title='dsb.settings.channel_settings' section={settingsTarget} />
      )}
    </div>
  )
}
