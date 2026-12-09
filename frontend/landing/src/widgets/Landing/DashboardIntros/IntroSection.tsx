import { useInView } from 'motion/react'
import { Activity, useRef } from 'react'

import useTrans from '~/hooks/useTrans'

import useSalon from '../salon/dashboard_intros/intro_section'
import ChecklistItem from './ChecklistItem'
import INTROS from './constant'
import type { TIntroSection } from './spec'

type TProps = {
  id: TIntroSection
}

export default function IntroSection({ id }: TProps) {
  const demoRef = useRef<HTMLDivElement>(null)
  const demoVisible = useInView(demoRef, { margin: '120px 0px' })
  const { title, desc, color, items, demo: Demo } = INTROS[id]
  const { t } = useTrans()
  const s = useSalon(id)

  return (
    <section id={`classic-${id}`} className={s.wrapper}>
      <h3 className='text-xl font-semibold'>{t(title)}</h3>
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
