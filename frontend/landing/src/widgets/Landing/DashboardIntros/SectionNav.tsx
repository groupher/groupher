import useTrans from '~/hooks/useTrans'

import useSalon from '../salon/dashboard_intros/section_nav'
import INTROS, { SECTIONS } from './constant'
import type { TIntroSection } from './spec'

export default function SectionNav({ active }: { active: TIntroSection }) {
  const { t } = useTrans()
  const s = useSalon()
  return (
    <nav className={s.wrapper} aria-labelledby='dashboard-title'>
      {SECTIONS.map((id) => {
        const { title, color, icon: Icon } = INTROS[id]
        const current = active === id
        return (
          <a
            key={id}
            href={`#dashboard-${id}`}
            aria-current={current ? 'location' : undefined}
            className={s.link(current, color)}
          >
            <Icon className={s.icon} />
            {t(title)}
          </a>
        )
      })}
    </nav>
  )
}
