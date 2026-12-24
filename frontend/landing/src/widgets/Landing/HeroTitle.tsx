import type { ReactNode } from 'react'

import useTrans from '~/hooks/useTrans'

import useSalon from './salon/hero_title'

export default function HeroTitle() {
  const { t } = useTrans()
  const s = useSalon()
  const title = t('landing.hero.rich_title')
  const parts: ReactNode[] = []
  let cursor = 0

  for (const match of title.matchAll(/<em>([^<]+)<\/em>/g)) {
    const [tag, text] = match
    parts.push(title.slice(cursor, match.index))
    parts.push(
      <span key={match.index} className={s.emphasis}>
        {text}
      </span>,
    )
    cursor = match.index + tag.length
  }

  return (
    <h1 className={s.title}>
      {parts}
      {title.slice(cursor)}
    </h1>
  )
}
