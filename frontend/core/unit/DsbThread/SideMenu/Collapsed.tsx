'use client'

import useTrans from '~/hooks/useTrans'
import { dsbRoutes, Link as PlatformLink, parseDsbPathname } from '~/platform'
import useCommunity from '~/stores/community/hooks'

import DsbMenuIcon from './icons'
import { menuViewForPath, settingsTargetForView } from './navigation'
import useSalon, { cn } from './salon/collapsed'
import type { TSubMenuItem } from './spec'
import useConfirmedWorkspaceLocation from './useConfirmedWorkspaceLocation'
import useWorkspaceMenuAccess from './useWorkspaceMenuAccess'

type TProps = {
  activeSlug: string | null
  baseRoute: string
  className?: string
  defaultSlug: string
  items: readonly TSubMenuItem[]
  onExpand: () => void
}

export default function Collapsed({
  activeSlug: activeSlugProp,
  baseRoute,
  className,
  defaultSlug,
  items,
  onExpand,
}: TProps) {
  const { slug: community } = useCommunity()
  const { t } = useTrans()
  const currentCommunity = community
  const s = useSalon()
  const { canAccess } = useWorkspaceMenuAccess()
  const { pathname, searchStr } = useConfirmedWorkspaceLocation()
  const subTab = parseDsbPathname(pathname)?.segments[1]
  const sectionSettings = settingsTargetForView(menuViewForPath(pathname))
  const search = new URLSearchParams(searchStr)
  const activeSlug = activeSlugProp ?? (subTab === 'ticket' ? defaultSlug : subTab) ?? defaultSlug

  return (
    <div className={cn(s.wrapper, className)}>
      <div className={s.menu} aria-label={t('dsb.aria.dashboard_menu')}>
        <button
          type='button'
          className={s.toggleItem}
          aria-label={t('dsb.aria.expand_dashboard_submenu')}
          onClick={onExpand}
        >
          <DsbMenuIcon type='sidebar' className={s.icon} />
        </button>

        <div className={s.group}>
          {items
            .filter((item) => canAccess(`${baseRoute}/${item.path}`))
            .map((item) => {
              const isActive = item.slug === activeSlug
              const title = t(item.title)
              const section = item.path ? `${baseRoute}/${item.path}` : baseRoute
              const target = dsbRoutes.section({
                community: currentCommunity,
                section,
              })

              return (
                <PlatformLink
                  key={item.slug}
                  route={target}
                  navigation='router'
                  className={cn(s.item, isActive && s.itemActive)}
                  title={title}
                  aria-label={title}
                  aria-current={isActive ? 'page' : undefined}
                  preserveSearch
                >
                  <DsbMenuIcon type={item.icon} className={s.icon} />
                </PlatformLink>
              )
            })}
          {sectionSettings && canAccess(sectionSettings) && (
            <PlatformLink
              route={dsbRoutes.section({
                community,
                section: sectionSettings,
                search: { lang: search.get('lang'), mode: search.get('mode') },
              })}
              navigation='router'
              className={s.item}
              aria-label={t('dsb.settings.channel_settings')}
              title={t('dsb.settings.channel_settings')}
            >
              <DsbMenuIcon type='layout' className={s.icon} />
            </PlatformLink>
          )}
        </div>
      </div>
    </div>
  )
}
