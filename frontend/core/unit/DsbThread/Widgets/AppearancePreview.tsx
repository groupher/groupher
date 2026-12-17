import type { CSSProperties } from 'react'

import useTrans from '~/hooks/useTrans'

import type { Appearance } from './AppearanceFields'
import useSalon from './salon'

export default function AppearancePreview({
  appearance,
  loaderUrl,
}: {
  appearance: Appearance
  loaderUrl: string
}) {
  const s = useSalon()
  const { t } = useTrans()
  const { theme, wallpaper, accentLight, accentDark, inkLight, inkDark } = appearance
  const style = {
    colorScheme: theme === 'system' ? 'light dark' : theme,
    '--widget-preview-accent': `light-dark(${accentLight}, ${accentDark})`,
    '--widget-preview-ink': `light-dark(${inkLight}, ${inkDark})`,
  } as CSSProperties
  const asset = wallpaper === 'amber-mauve' ? 'amber-mauve-phone.webp' : `${wallpaper}.svg`
  const paint =
    wallpaper === 'none' ? 'none' : `url("${new URL('/landing/wallpaper/' + asset, loaderUrl)}")`

  return (
    <figure
      className={s.appearancePreview}
      style={style}
      aria-label={t('dsb.widget.appearance.preview')}
    >
      <div
        className={s.previewPanel}
        style={{
          backgroundColor: 'light-dark(#fff, #191c22)',
          color: 'light-dark(#1e2533, #eeeeef)',
        }}
      >
        <div
          className={s.previewWallpaper}
          style={{ backgroundImage: `linear-gradient(0deg, #18203b, #18203b38), ${paint}` }}
        >
          {t('dsb.widget.appearance.preview')}
        </div>
        <div className={s.previewContent}>{t('dsb.widget.appearance.sample')}</div>
        <div className={s.previewTab} style={{ color: 'var(--widget-preview-accent)' }}>
          Post
        </div>
      </div>
      <span
        aria-hidden='true'
        className={s.previewLauncher}
        style={{
          backgroundColor: 'var(--widget-preview-accent)',
          color: 'var(--widget-preview-ink)',
        }}
      >
        <svg
          viewBox='0 0 24 24'
          width='22'
          height='22'
          fill='none'
          stroke='currentColor'
          strokeWidth='2'
        >
          <path d='M4 5h16v11H10l-5 4v-4H4zM8 9h8m-8 3h5' />
        </svg>
      </span>
    </figure>
  )
}
