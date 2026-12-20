import { type ReactNode, useState } from 'react'

import type { MonitorPeriod } from '~/graphql/generated/enums'
import useTrans from '~/hooks/useTrans'

import useSalon from './salon/groups'

const labels = {
  TODAY: 'monitor.today',
  YESTERDAY: 'monitor.yesterday',
  PAST_WEEK: 'monitor.pastWeek',
  PAST_MONTH: 'monitor.pastMonth',
  EARLIER: 'monitor.earlier',
  UNKNOWN: 'monitor.unknownCreatedAt',
} as const

export default function FindingGroups({
  groups,
  selected,
  selectedCount,
  onSelect,
  children,
}: {
  groups: { period: MonitorPeriod; count: number }[]
  selected?: MonitorPeriod
  selectedCount?: number
  onSelect: (period: MonitorPeriod) => void
  children: ReactNode
}) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const [collapsed, setCollapsed] = useState<MonitorPeriod[]>([])
  const visible: { period: MonitorPeriod; count: number | null }[] = [...groups]
  if (selected && !visible.some((group) => group.period === selected)) {
    visible.push({ period: selected, count: selectedCount ?? null })
    const order = Object.keys(labels)
    visible.sort((left, right) => order.indexOf(left.period) - order.indexOf(right.period))
  }
  return (
    <div className={s.wrapper}>
      {!visible.length && children}
      {visible.map((group) => {
        const expanded = selected === group.period && !collapsed.includes(group.period)
        return (
          <section key={group.period} className={s.group}>
            <button
              type='button'
              className={s.heading}
              aria-label={`${t(labels[group.period])} · ${group.count == null ? '—' : Intl.NumberFormat(locale).format(group.count)}`}
              aria-expanded={expanded}
              aria-controls={`monitor-group-${group.period}`}
              onClick={() => {
                if (selected === group.period)
                  setCollapsed((previous) =>
                    previous.includes(group.period)
                      ? previous.filter((period) => period !== group.period)
                      : [...previous, group.period],
                  )
                else {
                  setCollapsed((previous) => previous.filter((period) => period !== group.period))
                  onSelect(group.period)
                }
              }}
            >
              <span className={s.headingContent}>
                <span>
                  {expanded ? '⌄' : '›'} {t(labels[group.period])}
                </span>
                <span className={s.count}>
                  {group.count == null ? '—' : Intl.NumberFormat(locale).format(group.count)}
                </span>
              </span>
            </button>
            {expanded && <div id={`monitor-group-${group.period}`}>{children}</div>}
          </section>
        )
      })}
    </div>
  )
}
