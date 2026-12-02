import { useInView } from 'motion/react'
import { Activity, useEffect, useRef } from 'react'

import useTrans from '~/hooks/useTrans'

import useSalon from '../salon/dashboard_intros/intro_section'
import ChecklistItem from './ChecklistItem'
import INTROS from './constant'
import type { TIntroSection } from './spec'

type TProps = {
  id: TIntroSection
  inset: number
  onVisibilityChange: (id: TIntroSection, inView: boolean) => void
}

export default function IntroSection({ id, inset, onVisibilityChange }: TProps) {
  const ref = useRef<HTMLElement>(null)
  const demoRef = useRef<HTMLDivElement>(null)
  const atReadingLine = useInView(ref, { margin: `${-inset}px 0px` })
  const demoVisible = useInView(demoRef, { margin: '120px 0px' })
  const { title, desc, color, items, demo: Demo } = INTROS[id]
  const { t } = useTrans()
  const s = useSalon(id)

  useEffect(() => {
    onVisibilityChange(id, atReadingLine)
  }, [atReadingLine, id, onVisibilityChange])

  return (
    <section
      ref={ref}
      id={`dashboard-${id}`}
      aria-labelledby={`dashboard-heading-${id}`}
      tabIndex={-1}
      className={s.wrapper}
    >
      <div aria-hidden='true' className={s.mobileBackground} />
      <h3 id={`dashboard-heading-${id}`} className={s.heading}>
        {t(title)}
      </h3>
      <p className={s.summary}>{t(desc)}</p>
      <div ref={demoRef} className={s.frame}>
        <div className={s.canvas}>
          <Activity mode={demoVisible ? 'visible' : 'hidden'}>
            <Demo />
          </Activity>
        </div>
      </div>
      <ul className={s.checklist}>
        {items.map((itemKey) => (
          <ChecklistItem key={itemKey} color={color} text={t(itemKey)} />
        ))}
      </ul>
    </section>
  )
}
