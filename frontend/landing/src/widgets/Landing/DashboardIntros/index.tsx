import { useCallback, useRef, useState } from 'react'

import useTrans from '~/hooks/useTrans'
import useWindowResize from '~/hooks/useWindowResize'

import useSalon from '../salon/dashboard_intros'
import { chapters } from './catalog'
import Chapter from './Chapter'
import SectionNav from './SectionNav'

export default function DashboardIntros() {
  const [active, setActive] = useState<string>(chapters[0].id)
  const visible = useRef(new Set<string>())
  const reportVisibility = useCallback((id: string, inView: boolean) => {
    if (inView) visible.current.add(id)
    else visible.current.delete(id)

    // Adjacent sections can both touch the reading line at their shared edge.
    const current = chapters.find((section) => visible.current.has(section.id))
    if (current) setActive(current.id)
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
        <div className={s.columns}>
          <SectionNav active={active} />
          <div className={s.chapters}>
            {chapters.map((chapter) => (
              <Chapter
                key={chapter.id}
                chapter={chapter}
                inset={inset}
                onVisibilityChange={reportVisibility}
              />
            ))}
          </div>
        </div>
      </div>
    </section>
  )
}
