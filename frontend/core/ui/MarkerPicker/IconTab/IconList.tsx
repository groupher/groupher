'use client'

import {
  PROVIDERS,
  type IconHubManifest,
  type TIconName,
  type TPickerProvider,
  type TDevLogo,
} from '@groupher/icons/iconhub'
import { type FC, useMemo } from 'react'

import useTrans from '~/hooks/useTrans'
import type { TMarkerValue } from '~/spec'

import type { TDevLogoOption, TIconListOption, TIconOption, TIconSelect } from '../spec'
import VirtualList from '../VirtualList'
import IconListItem from './IconListItem'
import useSalon from './salon'
import { isDevLogoOption, isSelectedIconOption } from './selection'

type TProps = {
  manifest: IconHubManifest
  providerTab: TPickerProvider
  query: string
  selectedValue: TMarkerValue
  activeColor?: string
  activeBg?: string
  onSelect: TIconSelect
}

const normalizeQuery = (value: string): string => value.trim().toLowerCase().replaceAll(/\s+/g, '-')

const toDevLogoOption = (name: TDevLogo): TDevLogoOption => ({
  type: 'dev',
  name,
})

const IconList: FC<TProps> = ({
  manifest,
  providerTab,
  query,
  selectedValue,
  activeColor,
  activeBg,
  onSelect,
}) => {
  const s = useSalon()
  const { t } = useTrans()

  const iconOptions = useMemo<TIconListOption[]>(() => {
    const providerIcons =
      providerTab === 'all'
        ? [
            ...PROVIDERS.flatMap((provider) =>
              manifest[provider].icons.map<TIconOption>((name) => ({
                type: 'icon' as const,
                provider,
                name,
              })),
            ),
            ...(manifest.devicon.icons as TDevLogo[]).map(toDevLogoOption),
          ]
        : manifest[providerTab].icons.map<TIconOption>((name) => ({
            type: 'icon' as const,
            provider: providerTab,
            name,
          }))

    const normalizedQuery = normalizeQuery(query)
    if (!normalizedQuery) return providerIcons

    return providerIcons.filter(({ name }) => {
      const normalizedName = name.toLowerCase()
      return (
        normalizedName.includes(normalizedQuery) ||
        normalizedName.replaceAll('-', '').includes(normalizedQuery.replaceAll('-', ''))
      )
    })
  }, [manifest, providerTab, query])

  if (iconOptions.length === 0) {
    return <div className={s.emptyState}>{t('no_icon_found')}</div>
  }

  return (
    <VirtualList
      items={iconOptions}
      viewportClassName={s.viewport}
      gridRowClassName={s.gridRow}
      itemClassName={s.cell}
      itemActiveClassName={s.cellActive}
      onItemClick={(item) =>
        isDevLogoOption(item)
          ? onSelect('dev', item.name)
          : onSelect(item.provider, item.name as TIconName)
      }
      isActive={(item) => isSelectedIconOption(selectedValue, item)}
      getItemKey={(item) =>
        isDevLogoOption(item) ? `dev-${item.name}` : `${item.provider}-${item.name}`
      }
      ItemContent={(props) => (
        <IconListItem
          {...props}
          sprite={isDevLogoOption(props.item) ? undefined : manifest[props.item.provider].sprite}
          activeColor={activeColor}
          activeBg={activeBg}
        />
      )}
    />
  )
}

export default IconList
