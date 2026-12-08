import { useState } from 'react'

import useTrans from '~/hooks/useTrans'

import AppearancePreview from './AppearancePreview'
import useSalon from './salon'

export type Appearance = {
  theme: string
  wallpaper: string
  accentLight: string
  accentDark: string
  inkLight: string
  inkDark: string
}

const wallpapers = ['none', 'amber-mauve', 'sky-mauve-blue', 'stone-green'] as const
const themes = ['system', 'light', 'dark'] as const

export default function AppearanceFields({
  appearance,
  loaderUrl,
}: {
  appearance: Appearance
  loaderUrl: string
}) {
  const s = useSalon()
  const { t } = useTrans()
  const [theme, setTheme] = useState(appearance.theme)
  const [wallpaper, setWallpaper] = useState(appearance.wallpaper)

  return (
    <fieldset className={s.form}>
      <legend>{t('dsb.widget.appearance.title')}</legend>
      <label className={s.field}>
        {t('dsb.widget.appearance.theme')}
        <select
          name='theme'
          className={s.input}
          value={theme}
          onChange={(event) => setTheme(event.target.value)}
        >
          {themes.map((value) => (
            <option key={value} value={value}>
              {t(`dsb.widget.appearance.${value}`)}
            </option>
          ))}
        </select>
      </label>
      <label className={s.field}>
        {t('dsb.widget.appearance.wallpaper')}
        <select
          name='wallpaper'
          className={s.input}
          value={wallpaper}
          onChange={(event) => setWallpaper(event.target.value)}
        >
          {wallpapers.map((value) => (
            <option key={value} value={value}>
              {t(`dsb.widget.appearance.${value}`)}
            </option>
          ))}
        </select>
      </label>
      <p className={s.hint}>{t('dsb.widget.appearance.accent')}</p>
      <AppearancePreview appearance={{ ...appearance, theme, wallpaper }} loaderUrl={loaderUrl} />
    </fieldset>
  )
}
