import { useCallback, useRef, useState } from 'react'

import useTrans from '~/hooks/useTrans'
import useWindowResize from '~/hooks/useWindowResize'

import useSalon from '../salon/dashboard_intros'
import Backdrop from './Backdrop'
import { SECTIONS } from './constant'
import IntroSection from './IntroSection'
import SectionNav from './SectionNav'
import type { TIntroSection } from './spec'

import './styles.css'

export default function DashboardIntros() {
  const [active, setActive] = useState<TIntroSection>(SECTIONS[0])
  const visible = useRef(new Set<TIntroSection>())
  const reportVisibility = useCallback((id: TIntroSection, inView: boolean) => {
    if (inView) visible.current.add(id)
    else visible.current.delete(id)

    // Adjacent sections can both touch the reading line at their shared edge.
    const current = SECTIONS.find((section) => visible.current.has(section))
    if (current) setActive(current)
  }, [])
  const { height = 0 } = useWindowResize()
  const inset = Math.max(0, Math.floor(height / 2) - 1)
  const { t } = useTrans()
  const s = useSalon()

  return (
    <section
      className={s.wrapper}
      data-landing-section='dashboard'
      aria-labelledby='dashboard-title'
    >
      <header className={s.slogan}>
        <h2 id='dashboard-title' className={s.title}>
          {t('landing.dashboard.title')}
        </h2>
        <p className={s.desc}>{t('landing.dashboard.desc')}</p>
      </header>

      <div className={s.body}>
        <Backdrop active={active} />
        <div className={s.columns}>
          <SectionNav active={active} />
          <div className={s.chapters}>
            {SECTIONS.map((id) => (
              <IntroSection key={id} id={id} inset={inset} onVisibilityChange={reportVisibility} />
            ))}
          </div>
        </div>
      </div>
    </section>
  )
}
