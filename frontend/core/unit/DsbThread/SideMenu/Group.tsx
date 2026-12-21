import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import useTrans from '~/hooks/useTrans'
import { dsbRoutes, Link, parseDsbPathname } from '~/platform'
import useCommunity from '~/stores/community/hooks'

import { DSB_MENU_ICON } from '../constant'
import type { TDsbMenuGroup } from '../spec'
import ActiveMark from './ActiveMark'
import { activeMenuItem, resolveMenuTarget } from './navigation'
import useSalon, { cn } from './salon/group'
import useConfirmedWorkspaceLocation from './useConfirmedWorkspaceLocation'
import useWorkspaceMenuAccess from './useWorkspaceMenuAccess'

type TProps = {
  group: TDsbMenuGroup
  fold: boolean
  onFold: (fold: boolean) => void
}

const Group: FC<TProps> = ({ group, fold, onFold }) => {
  const { slug: community } = useCommunity()
  const { pathname, searchStr } = useConfirmedWorkspaceLocation()
  const routeMeta = parseDsbPathname(pathname)
  const currentCommunity = routeMeta?.community ?? community
  const { t } = useTrans()

  const s = useSalon({ fold })
  const { canAccess } = useWorkspaceMenuAccess()
  const visibleChildren = group.children.flatMap((item) => {
    const itemPath = resolveMenuTarget(item.slug, canAccess)
    return itemPath ? [{ item, itemPath }] : []
  })
  if (!visibleChildren.length) return null
  const overviewPath = canAccess(group.overviewSlug)
    ? group.overviewSlug
    : visibleChildren[0].itemPath

  return (
    <div className={s.wrapper}>
      <div className={s.folder}>
        <Link
          route={dsbRoutes.section({
            community: currentCommunity,
            section: overviewPath,
            search: {
              lang: new URLSearchParams(searchStr).get('lang'),
              mode: new URLSearchParams(searchStr).get('mode'),
            },
          })}
          navigation='router'
          className={s.folderLink}
          preserveSearch={false}
        >
          <div className={s.iconBox}>
            {group.icon === DSB_MENU_ICON.BASIC && <Icon.Info className={s.menuIcon} />}
            {group.icon === DSB_MENU_ICON.CMS && (
              <Icon.GearFine className={cn(s.menuIcon, 'size-4 -mt-px')} />
            )}
            {group.icon === DSB_MENU_ICON.MONITORING && <Icon.Pulse className={s.menuIcon} />}
            {group.icon === DSB_MENU_ICON.ANALYSIS && <Icon.Pulse className={s.menuIcon} />}
            {group.icon === DSB_MENU_ICON.BIND && <Icon.Link className={s.menuIcon} />}
          </div>
          <h3 className={s.title}>{t(group.title)}</h3>
        </Link>
        <button
          type='button'
          className={s.foldBtn}
          aria-label={t(fold ? 'dsb.workspace.expand_group' : 'dsb.workspace.collapse_group', {
            group: t(group.title),
          })}
          aria-expanded={!fold}
          onClick={() => onFold(!fold)}
        >
          <Icon.CaretLeft className={s.arrowIcon} />
        </button>
      </div>

      {!fold && (
        <div className={s.menu}>
          {visibleChildren.map(({ item, itemPath }) => {
            const isActive = activeMenuItem(pathname, item.slug, item.exact)
            const itemRoute = dsbRoutes.section({
              community: currentCommunity,
              section: itemPath,
              search: {
                lang: new URLSearchParams(searchStr).get('lang'),
                mode: new URLSearchParams(searchStr).get('mode'),
              },
            })

            return (
              <Link
                key={item.slug}
                route={itemRoute}
                navigation='router'
                className={cn(s.item, isActive && s.itemActive)}
                aria-current={isActive ? 'page' : undefined}
                preserveSearch={false}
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
