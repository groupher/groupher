import * as Icon from '@groupher/icons/site'
import { useLocation } from '@tanstack/react-router'
import type { FC, ReactNode } from 'react'

import { Link } from '~/platform'
import MarkerRender from '~/render/MarkerRender'

import { useDocCollection } from '../collection'
import { collectionHref } from '../helper'
import { getNodeHref, getNodeMarker, isActiveHref, isExternalHref } from '../Tree/helper'
import useSalon from './salon/item'
import type { TTreeTocItem, TTreeTocSelectHandler } from './spec'

type TProps = {
  item: TTreeTocItem
  onSelect: TTreeTocSelectHandler
}

const Item: FC<TProps> = ({ item, onSelect }) => {
  const { pathname } = useLocation()
  const href = getNodeHref(item)
  const external = isExternalHref(href)
  const active = isActiveHref(pathname, href)
  const { selected } = useDocCollection()
  const s = useSalon({ active })
  const marker = getNodeMarker(item)
  const title = item.title || 'Untitled'

  const content: ReactNode = (
    <>
      <span className={s.marker}>
        {marker ? (
          <MarkerRender value={marker} size={4} tone={active ? 'primary' : 'digest'} />
        ) : (
          <Icon.FileText className={s.fallbackIcon} />
        )}
      </span>
      <span className={s.title}>{title}</span>
      {external && <Icon.OpenExternal className={s.externalIcon} />}
    </>
  )

  if (external) {
    return (
      <a
        className={s.link}
        href={href}
        target='_blank'
        rel='noreferrer'
        onClick={() => onSelect(item)}
      >
        {content}
      </a>
    )
  }

  return (
    <Link
      className={s.link}
      href={collectionHref(href, selected.slug)}
      navigation='router'
      onClick={() => onSelect(item)}
    >
      {content}
    </Link>
  )
}

export default Item
