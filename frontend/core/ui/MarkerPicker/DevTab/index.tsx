'use client'

import { type TDevLogo } from '@groupher/icons/iconhub'
import { type FC, useMemo } from 'react'

import { MARKER } from '~/const/marker'
import type { TMarkerValue } from '~/spec'

import useSalon from '../IconTab/salon'
import VirtualList from '../VirtualList'
import LogoContent from './LogoContent'

type TProps = {
  names: TDevLogo[]
  query: string
  selectedValue: TMarkerValue
  activeBg?: string
  onSelect: (name: TDevLogo) => void
}

const normalizeQuery = (value: string): string => value.trim().toLowerCase().replaceAll(/\s+/g, '')

const isSelectedDevLogo = (selectedValue: TMarkerValue, name: TDevLogo): boolean =>
  selectedValue.type === MARKER.ICON &&
  selectedValue.provider === 'dev' &&
  selectedValue.name === name

const DevTab: FC<TProps> = ({ names, query, selectedValue, activeBg, onSelect }) => {
  const s = useSalon()

  const logos = useMemo<TDevLogo[]>(() => {
    const normalizedQuery = normalizeQuery(query)
    if (!normalizedQuery) return names

    return names.filter((name) => name.includes(normalizedQuery))
  }, [names, query])

  return logos.length === 0 ? (
    <div className={s.emptyState}>no logo found</div>
  ) : (
    <VirtualList
      items={logos}
      viewportClassName={s.devViewport}
      gridRowClassName={s.gridRow}
      itemClassName={s.devCell}
      itemActiveClassName={s.cellActive}
      onItemClick={onSelect}
      isActive={(item) => isSelectedDevLogo(selectedValue, item)}
      getItemKey={(item) => item}
      ItemContent={(props) => <LogoContent {...props} activeBg={activeBg} />}
    />
  )
}

export default DevTab
