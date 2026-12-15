'use client'

/*
 * ThemeSwitch
 */

import MoonSVG from '@groupher/icons/site/Moon'
import PlanetSVG from '@groupher/icons/site/Planet'
import SunSVG from '@groupher/icons/site/Sun'
import type { FC } from 'react'

import { THEME_MODE } from '~/const/theme'
import useDidMount from '~/hooks/useDidMount'
import useTheme from '~/hooks/useTheme'
import useThemeLoop from '~/hooks/useThemeLoop'
import type { TSpace } from '~/spec'

import useSalon, { cn } from './salon'

type TProps = TSpace

const ThemeSwitch: FC<TProps> = ({ ...spacing }) => {
  const s = useSalon({ ...spacing })
  const { themeMode, changeMode } = useTheme()
  const { getNextThemeMode, getAriaLabel } = useThemeLoop()
  const mounted = useDidMount()

  const renderThemeMode = mounted ? themeMode : THEME_MODE.SYSTEM
  const ariaLabel = mounted ? getAriaLabel() : `${THEME_MODE.SYSTEM} mode`

  const handleToggle = () => {
    const nextMode = getNextThemeMode()
    changeMode(nextMode)
  }

  return (
    <div className={s.wrapper}>
      <button
        type='button'
        id='theme-toggle'
        className={s.button}
        title={ariaLabel}
        aria-label={ariaLabel}
        onClick={handleToggle}
        aria-live='polite'
      >
        {renderThemeMode === THEME_MODE.LIGHT && (
          <div className={s.iconBox}>
            <SunSVG className={s.icon} />
          </div>
        )}
        {renderThemeMode === THEME_MODE.DARK && (
          <div className={s.iconBox}>
            <MoonSVG className={s.icon} />
          </div>
        )}
        {renderThemeMode === THEME_MODE.SYSTEM && (
          <div className={s.iconBox}>
            <PlanetSVG className={cn(s.icon, 'size-4.5')} />
          </div>
        )}
      </button>
    </div>
  )
}

export default ThemeSwitch
