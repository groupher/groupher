import MoonSVG from '@groupher/icons/site/Moon'
import SunSVG from '@groupher/icons/site/Sun'

import THEME from '~/const/theme'
import useDidMount from '~/hooks/useDidMount'
import useTheme from '~/hooks/useTheme'
import useTrans from '~/hooks/useTrans'
import type { TSpace } from '~/spec'

import useSalon, { cn } from './salon/preview'

export default function ThemeSwitchPreview({ ...spacing }: TSpace) {
  const s = useSalon(spacing)
  const { theme, preview } = useTheme()
  const { t } = useTrans()

  const mounted = useDidMount()

  if (!mounted) {
    return null
  }

  return (
    <div className={s.wrapper}>
      <button
        type='button'
        className={cn(s.section, theme === THEME.LIGHT && s.sectionActive)}
        onClick={() => preview(THEME.LIGHT)}
      >
        {theme === THEME.LIGHT && <SunSVG className={s.icon} />}
        <div className={cn(s.title, theme === THEME.LIGHT && s.active)}>
          {t('dsb.section_label.theme.light')}
        </div>
      </button>

      <div className={s.divider} />

      <button
        type='button'
        className={cn(s.section, theme === THEME.DARK && s.sectionActive)}
        onClick={() => preview(THEME.DARK)}
      >
        {theme === THEME.DARK && <MoonSVG className={s.icon} />}
        <div className={cn(s.title, theme === THEME.DARK && s.active)}>
          {t('dsb.section_label.theme.dark')}
        </div>
      </button>
    </div>
  )
}
