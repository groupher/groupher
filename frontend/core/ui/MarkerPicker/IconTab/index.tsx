'use client'

import {
  getIconFilePath,
  loadIconHubManifest,
  type IconHubManifest,
  getDevLogoFilePath,
  type TIconName,
  type TDevLogo,
} from '@groupher/icons/iconhub'
import { type FC, useEffect, useState } from 'react'

import { MARKER } from '~/const/marker'

import DevTab from '../DevTab'
import type { TIconSelect, TIconTabProps, TPickerTabProvider } from '../spec'
import FootTab from './FootTab'
import IconList from './IconList'
import useSalon from './salon'
import SearchBar from './SearchBar'

const IconTab: FC<TIconTabProps> = ({
  panelOpen,
  selectedValue,
  activeColor,
  activeBg,
  onChange,
}) => {
  const s = useSalon()
  const [providerTab, setProviderTab] = useState<TPickerTabProvider>('all')
  const [query, setQuery] = useState('')
  const [manifest, setManifest] = useState<IconHubManifest>()
  const [loadFailed, setLoadFailed] = useState(false)
  const [attempt, setAttempt] = useState(0)

  useEffect(() => {
    if (!panelOpen) return
    let active = true
    void loadIconHubManifest().then(
      (result) => {
        if (active) {
          setManifest(result)
          setLoadFailed(false)
        }
      },
      () => {
        if (active) setLoadFailed(true)
      },
    )
    return () => {
      active = false
    }
  }, [panelOpen, attempt])

  const handleSelect: TIconSelect = (provider, name) => {
    if (provider === 'dev') {
      handleDevSelect(name as TDevLogo)
      return
    }

    onChange({
      type: MARKER.ICON,
      provider,
      name: name as TIconName,
      src: getIconFilePath(provider, name),
      appearance: selectedValue.appearance,
    })
  }

  const handleDevSelect = (name: Parameters<typeof getDevLogoFilePath>[0]) => {
    onChange({
      type: MARKER.ICON,
      provider: 'dev',
      name,
      src: getDevLogoFilePath(name),
      appearance: selectedValue.appearance,
    })
  }

  return (
    <div className={s.wrapper}>
      <SearchBar value={query} onChange={setQuery} />
      <div className={s.listWrapper}>
        {panelOpen && loadFailed && (
          <button type='button' onClick={() => setAttempt((previous) => previous + 1)}>
            Retry loading icons
          </button>
        )}
        {panelOpen && manifest && providerTab === 'dev' && (
          <DevTab
            names={manifest.devicon.icons as TDevLogo[]}
            query={query}
            selectedValue={selectedValue}
            activeBg={activeBg}
            onSelect={handleDevSelect}
          />
        )}

        {panelOpen && manifest && providerTab !== 'dev' && (
          <IconList
            manifest={manifest}
            providerTab={providerTab}
            query={query}
            selectedValue={selectedValue}
            activeColor={activeColor}
            activeBg={activeBg}
            onSelect={handleSelect}
          />
        )}
      </div>
      <FootTab value={providerTab} onChange={setProviderTab} />
    </div>
  )
}

export default IconTab
