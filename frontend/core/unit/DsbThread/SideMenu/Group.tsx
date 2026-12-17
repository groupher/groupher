import { GATE_ACTION } from '@groupher/contracts/gate'
import * as Icon from '@groupher/icons/site'
import { useLocation } from '@tanstack/react-router'
import { type FC, useState } from 'react'

import { DSB_ROUTE } from '~/const/route'
import useGate from '~/hooks/useGate'
import useTrans from '~/hooks/useTrans'
import { dsbRoutes, Link, parseDsbPathname } from '~/platform'
import type { TDsbPath } from '~/spec'
import useCommunity from '~/stores/community/hooks'

import { DSB_MENU_ICON, MENU_VIEW } from '../constant'
import type { TDsbMenuGroup } from '../spec'
import ActiveMark from './ActiveMark'
import { dispatchMenuView, type TMenuView } from './events'
import useSalon, { cn } from './salon/group'
import { THREAD_MENU_CONFIG, THREAD_MENU_ROUTE_VIEW } from './ThreadMenu/registry'

type TProps = {
  activeMainTab: TDsbPath
  group: TDsbMenuGroup
}

const Group: FC<TProps> = ({ activeMainTab, group }) => {
  const { slug: community, ref } = useCommunity()
  const gate = useGate({ community: { slug: community, ref: ref ?? '' } })
  const { pathname, searchStr } = useLocation()
  const routeMeta = parseDsbPathname(pathname)
  const currentCommunity = routeMeta?.community ?? community
  const [foldState, setFoldState] = useState<boolean | null>(null)
  const fold = foldState ?? group.initFold
  const { t } = useTrans()

  const s = useSalon({ fold })

  return (
    <div className={s.wrapper}>
      <div className={s.folder}>
        <Link
          route={dsbRoutes.section({
            community: currentCommunity,
            section: group.overviewSlug,
          })}
          navigation='router'
          className={s.folderLink}
          preserveSearch
        >
          <div className={s.iconBox}>
            {group.icon === DSB_MENU_ICON.BASIC && <Icon.Info className={s.menuIcon} />}
            {group.icon === DSB_MENU_ICON.CMS && (
              <Icon.GearFine className={cn(s.menuIcon, 'size-4 -mt-px')} />
            )}
            {group.icon === DSB_MENU_ICON.ANALYSIS && <Icon.Pulse className={s.menuIcon} />}
            {group.icon === DSB_MENU_ICON.BIND && <Icon.Link className={s.menuIcon} />}
          </div>
          <h3 className={s.title}>{t(group.title)}</h3>
        </Link>
        <button
          type='button'
          className={s.foldBtn}
          aria-label={fold ? t('tags.fold.expand') : t('tags.fold.collapse')}
          aria-expanded={!fold}
          onClick={() => setFoldState(!fold)}
        >
          <Icon.CaretLeft className={s.arrowIcon} />
        </button>
      </div>

      {!fold && (
        <div className={s.menu}>
          {group.children
            .filter(
              (item) =>
                item.slug !== DSB_ROUTE.LOGS ||
                [
                  GATE_ACTION.LOGGER_READ,
                  GATE_ACTION.MCP_COMMUNITY_READ,
                  GATE_ACTION.API_OBSERVER_READ,
                ].some((action) =>
                  gate.can(action, {
                    scope: 'community',
                    community: currentCommunity,
                  }),
                ),
            )
            .map((item) => {
              const subPath = item.slug === DSB_ROUTE.OVERVIEW ? '' : item.slug
              const submenuView =
                THREAD_MENU_ROUTE_VIEW[item.slug as keyof typeof THREAD_MENU_ROUTE_VIEW]
              const submenuConfig = submenuView ? THREAD_MENU_CONFIG[submenuView] : null
              const itemPath = submenuConfig?.entryPath ?? subPath
              const isActive = item.slug === activeMainTab
              const itemRoute = dsbRoutes.section({
                community: currentCommunity,
                section: itemPath,
              })

              return (
                <Link
                  key={item.slug}
                  route={itemRoute}
                  navigation='router'
                  className={cn(s.item, isActive && s.itemActive)}
                  aria-current={isActive ? 'page' : undefined}
                  preserveSearch
                  onClick={() => {
                    if (submenuConfig) {
                      dispatchMenuView({
                        subTab: submenuConfig.entrySlug,
                        returnTo: `${pathname}${searchStr}`,
                        view: submenuView as TMenuView,
                      })
                    } else {
                      dispatchMenuView({
                        mainTab: item.slug,
                        view: MENU_VIEW.MAIN,
                      })
                    }
                  }}
                >
                  {isActive && (
                    <ActiveMark
                      scope='main'
                      bgClassName={s.itemActiveBg}
                      barClassName={s.itemActiveBar}
                    />
                  )}

                  <span className={s.itemLabel}>{t(item.title)}</span>
                </Link>
              )
            })}
        </div>
      )}
    </div>
  )
}

export default Group
