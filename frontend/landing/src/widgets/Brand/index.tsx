import * as Icon from '@groupher/icons/site'
import groupher from '@groupher/icons/svg/logos/Groupher.svg?raw'
import groupherLite from '@groupher/icons/svg/logos/GroupherLite.svg?raw'

import useSalon from './salon'

const LOGOS = [
  {
    title: 'Groupher',
    description: 'The primary logo for websites, publications, and presentations.',
    svg: groupher,
    id: 'groupher',
  },
  {
    title: 'Groupher Lite',
    description: 'The compact logo for favicons and other small placements.',
    svg: groupherLite,
    id: 'groupher-lite',
  },
].map(({ svg, ...logo }) => ({
  ...logo,
  src: `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`,
}))

export default function Brand() {
  const s = useSalon()

  return (
    <div className={s.wrapper} data-testid='brand-page'>
      <header className={s.header}>
        <h1 className={s.title}>Brand assets</h1>
        <p className={s.intro}>Official Groupher logos, ready to download and use.</p>
      </header>

      {LOGOS.map(({ title, description, src, id }) => (
        <section className={s.section} key={id} aria-labelledby={id}>
          <div className={s.sectionHeader}>
            <div>
              <h2 className={s.sectionTitle} id={id}>
                {title}
              </h2>
              <p className={s.description}>{description}</p>
            </div>
            <a
              className={s.download}
              href={src}
              download={`${id}.svg`}
              aria-label={`Download ${title} SVG`}
            >
              <Icon.DownloadSimple aria-hidden='true' className='size-4' />
              SVG
            </a>
          </div>

          <div className={s.previews}>
            <figure className={s.light}>
              <img className={s.logo} src={src} alt={title} width={112} height={112} />
              <figcaption className={s.caption}>Light background</figcaption>
            </figure>
            <figure className={s.dark}>
              <img className={s.logo} src={src} alt={title} width={112} height={112} />
              <figcaption className={s.caption}>Dark background</figcaption>
            </figure>
          </div>
        </section>
      ))}
    </div>
  )
}
