import * as Icon from '@groupher/icons/site'
import groupher from '@groupher/icons/svg/logos/Groupher.svg?raw'
import groupherLite from '@groupher/icons/svg/logos/GroupherLite.svg?raw'

import useTrans from '~/hooks/useTrans'

import useSalon from './salon'

const LOGOS = [
  {
    title: 'Groupher',
    description: 'landing.brand.primary',
    svg: groupher,
    id: 'groupher',
  },
  {
    title: 'Groupher Lite',
    description: 'landing.brand.lite',
    svg: groupherLite,
    id: 'groupher-lite',
  },
] as const

const LOGO_PREVIEWS = LOGOS.map(({ svg, ...logo }) => ({
  ...logo,
  src: `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`,
}))

export default function Brand() {
  const s = useSalon()
  const { t } = useTrans()

  return (
    <div className={s.wrapper} data-testid='brand-page'>
      <header className={s.header}>
        <h1 className={s.title}>{t('landing.brand.title')}</h1>
        <p className={s.intro}>{t('landing.brand.intro')}</p>
      </header>

      {LOGO_PREVIEWS.map(({ title, description, src, id }) => (
        <section className={s.section} key={id} aria-labelledby={id}>
          <div className={s.sectionHeader}>
            <div>
              <h2 className={s.sectionTitle} id={id}>
                {title}
              </h2>
              <p className={s.description}>{t(description)}</p>
            </div>
            <a
              className={s.download}
              href={src}
              download={`${id}.svg`}
              aria-label={t('landing.brand.download', { name: title })}
            >
              <Icon.DownloadSimple aria-hidden='true' className={s.downloadIcon} />
              SVG
            </a>
          </div>

          <div className={s.previews}>
            <figure className={s.light}>
              <img className={s.logo} src={src} alt={title} width={112} height={112} />
              <figcaption className={s.caption}>{t('landing.brand.light')}</figcaption>
            </figure>
            <figure className={s.dark}>
              <img className={s.logo} src={src} alt={title} width={112} height={112} />
              <figcaption className={s.caption}>{t('landing.brand.dark')}</figcaption>
            </figure>
          </div>
        </section>
      ))}
    </div>
  )
}
