import type { ReactNode } from 'react'

import useTrans from '~/hooks/useTrans'

import useSalon from './salon'

type Period = 'TODAY' | 'YESTERDAY' | 'PAST_WEEK' | 'PAST_MONTH' | 'EARLIER' | 'UNKNOWN'

type Group = { period: Period; count: number }

const labels = {
  TODAY: 'observer.today',
  YESTERDAY: 'observer.yesterday',
  PAST_WEEK: 'observer.pastWeek',
  PAST_MONTH: 'observer.pastMonth',
  EARLIER: 'observer.earlier',
  UNKNOWN: 'observer.unknownCreatedAt',
} as const

export default function ObserverGroups<Entry>({
  listClass,
  entries,
  groups,
  periodOf,
  render,
}: {
  listClass: string
  entries: readonly Entry[]
  groups: readonly Group[] | undefined
  periodOf: (entry: Entry) => Period | null | undefined
  render: (entry: Entry) => ReactNode
}) {
  const s = useSalon()
  const { t } = useTrans()

  if (!groups?.length) return <ul className={listClass}>{entries.map(render)}</ul>

  return groups.map(({ count, period }) => {
    const members = entries.filter((entry) => periodOf(entry) === period)

    if (!members.length) return null

    return (
      <details key={period} className={s.group} open>
        <summary className={s.heading}>
          {t(labels[period])} <span className={s.count}>{count}</span>
        </summary>
        <ul className={listClass}>{members.map(render)}</ul>
      </details>
    )
  })
}
