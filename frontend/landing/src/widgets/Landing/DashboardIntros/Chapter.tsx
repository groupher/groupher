import { inView } from 'motion/react'
import { useEffect, useRef } from 'react'

import useTrans from '~/hooks/useTrans'

import type { ChapterSpec } from './catalog'

type Props = {
  chapter: ChapterSpec
  inset: number
  onVisibilityChange: (id: string, visible: boolean) => void
}

export default function Chapter({ chapter, inset, onVisibilityChange }: Props) {
  const ref = useRef<HTMLElement>(null)
  const { t } = useTrans()
  const { id, title, cards } = chapter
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
      <h3
        id={`gallery-${id}`}
        className={id === 'appearance' ? 'sr-only' : 'mb-5 text-xl font-semibold'}
      >
        {t(title)}
      </h3>
      <div className='dashboard-masonry'>
        {cards.map((card: ChapterSpec['cards'][number]) => {
          const { key } = card
          if ('widget' in card) {
            const Widget = card.widget
            return (
              <figure key={key} className='dashboard-widget' aria-label={t(key)}>
                <Widget />
              </figure>
            )
          }

          const Preview = 'preview' in card ? card.preview : undefined
          return (
            <figure key={key} className='dashboard-tile'>
              {Preview ? (
                <Preview />
              ) : (
                <div aria-hidden='true' className='dashboard-tile-preview' />
              )}
              <figcaption>
                <strong>{t(key)}</strong>
                <p>{t(`${key}.desc` as const)}</p>
                <p>{t(`${key}.detail` as const)}</p>
                <span className='dashboard-tile-more'>{t('landing.gallery.more')} →</span>
              </figcaption>
            </figure>
          )
        })}
      </div>
    </section>
  )
}
