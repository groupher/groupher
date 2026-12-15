import ArrowSVG from '@groupher/icons/site/CaretLeft'
import LinkSVG from '@groupher/icons/site/Link'
import MoreSVG from '@groupher/icons/site/More'
import { type FC, Fragment, useState } from 'react'

import { DASHBOARD_LINK_TYPE } from '~/const/dashboard_link'
import useHeaderLinks from '~/hooks/useHeaderLinks'
import useNavActiveLayoutSalon from '~/hooks/useNavActiveLayoutSalon'
import useTrans from '~/hooks/useTrans'
import { Link } from '~/platform'
import useCommunity from '~/stores/community/hooks'
import Tooltip from '~/ui/Tooltip'

import {
  filterVisibleHeaderLinks,
  isHeaderLinkActive,
  moreTabLinkTitle,
  moreTabTitle,
} from './helper'
import useSalon, { cn } from './salon/sidebar_layout'
import type { TLinkGroup, TProps } from './spec'

const LinkGroup: FC<TLinkGroup> = ({ groupTitle, links, showMoreFold, activePath }) => {
  const s = useSalon()
  const activeStyle = useNavActiveLayoutSalon()
  const { t } = useTrans()

  const [menuOpen, setMenuOpen] = useState(false)
  const { slug } = useCommunity()
  const isLinkActive = (url: string) => isHeaderLinkActive(slug, activePath || '', url)
  const isGroupActive = links.some((item) => isLinkActive(item.url))

  if (!showMoreFold) return null

  return (
    <Tooltip
      content={
        <div className={s.menuPanel}>
          {links.map((item) => {
            const active = isLinkActive(item.url)

            return (
              <Link
                key={item.id}
                className={cn(s.menuItem, active && activeStyle.item)}
                href={item.url}
                navigation='document'
              >
                {moreTabLinkTitle(item, t)}
              </Link>
            )
          })}
        </div>
      }
      onHide={() => setMenuOpen(false)}
      onShow={() => setMenuOpen(true)}
      trigger='click'
      placement='bottom'
      offset={[-14, 5]}
    >
      {/* @ts-ignore */}
      <div className={cn(s.groupItem, (menuOpen || isGroupActive) && activeStyle.item)}>
        <MoreSVG className={cn(s.icon, (menuOpen || isGroupActive) && activeStyle.icon)} />
        {groupTitle}{' '}
        <ArrowSVG className={cn(s.arrowIcon, (menuOpen || isGroupActive) && activeStyle.icon)} />
      </div>
    </Tooltip>
  )
}

const CustomHeaderLinks: FC<TProps> = ({ links, activePath = '' }) => {
  const s = useSalon()
  const activeStyle = useNavActiveLayoutSalon()
  const { t } = useTrans()
  const { slug } = useCommunity()
  const { getCustomLinks } = useHeaderLinks()
  const resolvedLinks = filterVisibleHeaderLinks(links ?? getCustomLinks())

  return (
    <div className={s.wrapper}>
      {resolvedLinks.map((item) => {
        return (
          <Fragment key={item.id}>
            {item.type === DASHBOARD_LINK_TYPE.LINK ? (
              <Link
                className={cn(
                  s.linkItem,
                  isHeaderLinkActive(slug, activePath, item.url) && activeStyle.item,
                )}
                href={item.url}
                navigation='document'
              >
                <LinkSVG
                  className={cn(
                    s.icon,
                    'size-4',
                    isHeaderLinkActive(slug, activePath, item.url) && activeStyle.icon,
                  )}
                />
                {item.title}
              </Link>
            ) : (
              <LinkGroup
                groupTitle={moreTabTitle(item, t)}
                links={item.links}
                activePath={activePath}
                showMoreFold={item.links.length > 0}
              />
            )}
          </Fragment>
        )
      })}
    </div>
  )
}

export default CustomHeaderLinks
