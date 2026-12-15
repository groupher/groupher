'use client'

import {
  getDevLogoFilePath,
  getDevLogoSrc,
  getIconProviderLogoPath,
  PROVIDERS,
} from '@groupher/icons/iconhub'
import BlocksSVG from '@groupher/icons/site/SquaresFour'
import { type FC, useMemo } from 'react'

import useTrans from '~/hooks/useTrans'
import { PillTabs } from '~/ui/Switcher'
import type { TPillTabItem } from '~/ui/Switcher'

import type { TPickerTabProvider, TProviderTabsProps } from '../spec'
import useSalon from './salon/footer_tab'

const PROVIDER_KEYS = ['all', ...PROVIDERS, 'dev'] as const

const PROVIDER_ICON_MAP = {
  all: {
    iconComp: <BlocksSVG />,
  },
  fa: {
    icon: getIconProviderLogoPath('fa'),
  },
  lucide: {
    icon: getIconProviderLogoPath('lucide'),
  },
  heroicons: {
    icon: getIconProviderLogoPath('heroicons'),
  },
  phosphor: {
    icon: getIconProviderLogoPath('phosphor'),
  },
  dev: {
    icon: getDevLogoSrc(getDevLogoFilePath('devicon')),
  },
} as const

const getProviderLabel = (key: TPickerTabProvider, t: ReturnType<typeof useTrans>['t']): string => {
  switch (key) {
    case 'all':
      return t('all_icons')
    case 'fa':
      return 'Font Awesome'
    case 'lucide':
      return 'Lucide'
    case 'heroicons':
      return 'Heroicons'
    case 'phosphor':
      return 'Phosphor'
    case 'dev':
      return 'Devicon'
    default:
      return key
  }
}

const FootTab: FC<TProviderTabsProps> = ({ value, onChange }) => {
  const s = useSalon()
  const { t } = useTrans()
  const providerItems = useMemo<readonly TPillTabItem[]>(
    () =>
      PROVIDER_KEYS.map((key) => ({
        key,
        label: getProviderLabel(key, t),
        ...PROVIDER_ICON_MAP[key],
      })),
    [t],
  )

  return (
    <div className={s.wrapper}>
      <PillTabs
        items={providerItems}
        activeKey={value}
        size='small'
        left={4}
        onChange={(key) => onChange(key as TPickerTabProvider)}
      />
    </div>
  )
}

export default FootTab
