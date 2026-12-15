import { useAutoAnimate } from '@formkit/auto-animate/react'
import ArrowSVG from '@groupher/icons/site/CaretLeft'
import { type FC, Fragment } from 'react'

import { DASHBOARD_LINK_TYPE } from '~/const/dashboard_link'
import useTrans from '~/hooks/useTrans'
import { Link } from '~/platform'
import Tooltip from '~/ui/Tooltip'

import { filterVisibleHeaderLinks, moreTabLinkTitle, moreTabTitle } from './helper'
import useSalon from './salon/header_template'
import type { TLinkGroup, TProps } from './spec'

const DEFAULT_LINKS: TProps['links'] = []

const LinkGroup: FC<TLinkGroup> = ({ groupTitle, links, showMoreFold }) => {
  const s = useSalon()
  const { t } = useTrans()

  if (!showMoreFold) return null

  return (
    <Tooltip
      content={
        <div className={s.menuPanel}>
          {links.map((item) => (
            <Link className={s.linkItem} key={item.id} href={item.url} navigation='document'>
              {moreTabLinkTitle(item, t)}
            </Link>
          ))}
        </div>
      }
      placement='bottom'
      offset={[-5, 5]}
    >
      <div className={s.groupItem}>
        {groupTitle} <ArrowSVG className={s.arrowIcon} />
      </div>
    </Tooltip>
  )
}

const CustomHeaderLinks: FC<TProps> = ({ links = DEFAULT_LINKS }) => {
  const s = useSalon()
  const { t } = useTrans()
  const [animateRef] = useAutoAnimate()
  const visibleLinks = filterVisibleHeaderLinks(links)

  return (
    <div className={s.wrapper} ref={animateRef}>
      {visibleLinks.map((item) => (
        <Fragment key={item.id}>
          {item.type === DASHBOARD_LINK_TYPE.LINK ? (
            <Link className={s.linkItem} href={item.url} navigation='document'>
              {item.title}
            </Link>
          ) : (
            <LinkGroup
              groupTitle={moreTabTitle(item, t)}
              links={item.links}
              showMoreFold={item.links.length > 0}
            />
          )}
        </Fragment>
      ))}
    </div>
  )
}

export default CustomHeaderLinks
