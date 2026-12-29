import { useEffect, useRef } from 'react'

import useTrans from '~/hooks/useTrans'

import useSalon from '../salon/dashboard_intros/section_nav'
import { chapters } from './catalog'

export default function SectionNav({ active }: { active: string }) {
  const { t } = useTrans()
  const s = useSalon()
  const nav = useRef<HTMLElement>(null)
  useEffect(() => {
    const tree = nav.current
    const link = tree?.querySelector<HTMLElement>('[aria-current="location"]')
    if (!tree || !link) return
    const delta = link.getBoundingClientRect().top - tree.getBoundingClientRect().top
    if (delta < 0) tree.scrollTop += delta
    else if (delta + link.offsetHeight > tree.clientHeight)
      tree.scrollTop += delta + link.offsetHeight - tree.clientHeight
  }, [active])
  return (
    <nav ref={nav} className={s.wrapper} aria-labelledby='dashboard-title'>
      {chapters.map(({ id, color, title, icon: Icon }) => {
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
