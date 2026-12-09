import { inView } from 'motion/react'
import { useEffect, useRef } from 'react'

import useTrans from '~/hooks/useTrans'
import useTwBelt from '~/hooks/useTwBelt'

import type { ChapterSpec } from './catalog'
import { SECTIONS } from './constant'
import IntroSection from './IntroSection'

type Props = {
  chapter: ChapterSpec
  inset: number
  onVisibilityChange: (id: string, visible: boolean) => void
}

export default function Chapter({ chapter, inset, onVisibilityChange }: Props) {
  const ref = useRef<HTMLElement>(null)
  const { t } = useTrans()
  const { rainbow } = useTwBelt()
  const { id, title, cards, color, accent } = chapter
  useEffect(() => {
    if (!ref.current) return
    const leave = () => onVisibilityChange(id, false)
    const stop = inView(
      ref.current,
      () => {
        onVisibilityChange(id, true)
        return leave
      },
      { margin: `${-inset}px 0px` },
    )
    return () => {
      stop()
      leave()
    }
  }, [id, inset, onVisibilityChange])

  return (
    <section
      ref={ref}
      id={`dashboard-${id}`}
      tabIndex={-1}
      aria-labelledby={`gallery-${id}`}
      className='dashboard-chapter'
    >
      <h3 id={`gallery-${id}`} className='mb-5 text-xl font-semibold'>
        {t(title)}
      </h3>
      {id === 'classic' ? (
        SECTIONS.map((demo) => <IntroSection key={demo} id={demo} />)
      ) : (
        <div className='dashboard-masonry'>
          {cards.map((key: ChapterSpec['cards'][number], index) => (
            <figure
              key={key}
              className={`dashboard-tile ${index === accent ? rainbow(color, 'fg') : ''}`}
            >
              <div aria-hidden='true' className='dashboard-tile-preview' />
              <figcaption>
                <strong>{t(key)}</strong>
                <p>{t(`${key}.desc` as const)}</p>
                <p>{t(`${key}.detail` as const)}</p>
                <span className='dashboard-tile-more'>{t('landing.gallery.more')} →</span>
              </figcaption>
            </figure>
          ))}
        </div>
      )}
    </section>
  )
}
