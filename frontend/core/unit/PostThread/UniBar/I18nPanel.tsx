import * as Icon from '@groupher/icons/site'

import { LANGS_OPTIONS } from '~/const/languageOptions'
import useChangeI18n from '~/hooks/useChangeI18n'
import type { TLocale } from '~/spec'

import MenuBar from './MenuBar'
import useSalon from './salon/i18n_panel'

export default function I18nPanel() {
  const { locale, changeLocale } = useChangeI18n()

  const s = useSalon()

  return (
    <div className={s.wrapper}>
      {LANGS_OPTIONS.map((LANG) => {
        const LocalIconGlyph = LANG.icon

        return (
          <MenuBar
            key={LANG.value}
            active={locale === LANG.value}
            onClick={() => changeLocale(LANG.value as TLocale)}
          >
            <div className={s.iconBox}>
              {/* @ts-ignore */}
              <LocalIconGlyph />
            </div>
            {LANG.label}
            <div className='grow' />
            {LANG.value === locale && <Icon.Check className={s.checked} />}
          </MenuBar>
        )
      })}
    </div>
  )
}
