import useTrans from '~/hooks/useTrans'

const unitKeys = {
  TICKETS: 'monitor.tickets',
  COMMANDS: 'monitor.commands',
  CALLS: 'monitor.calls',
  REQUESTS: 'monitor.requests',
  DECISIONS: 'monitor.decisions',
  OCCURRENCES: 'monitor.occurrences',
} as const

type Impact = { count?: number | null; unit: keyof typeof unitKeys; unknown: boolean }

export default function FindingImpact({ impact }: { impact: Impact }) {
  const { t, locale } = useTrans()
  const count = impact.count == null ? '—' : Intl.NumberFormat(locale).format(impact.count)

  return (
    <span>
      {count} {t(unitKeys[impact.unit])}
      {impact.unknown && <> · {t('monitor.unknownImpact')}</>}
    </span>
  )
}
