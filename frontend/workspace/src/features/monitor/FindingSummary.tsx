import useTrans from '~/hooks/useTrans'
import { categoryLabel, severityLabel, suggestionLabel } from '~/unit/MonitorGroups/finding'
import FindingImpact from '~/unit/MonitorGroups/FindingImpact'

import useSalon from './salon/panel'
import type { ObservationFinding } from './sources'

const evaluationLabels = {
  HIT: 'monitor.detectionHit',
  RECOVERED: 'monitor.detectionRecovered',
  HOLD: 'monitor.detectionHold',
  INSUFFICIENT: 'monitor.detectionInsufficient',
  UNAVAILABLE: 'monitor.detectionUnavailable',
} as const

export default function FindingSummary({ finding }: { finding: ObservationFinding }) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const statusLabels = {
    OPEN: 'monitor.statusOpen',
    RESOLVED: 'monitor.statusResolved',
    IGNORED: 'monitor.statusIgnored',
  } as const
  const time = (value: string | null) =>
    value ? new Date(value).toLocaleString(locale) : t('monitor.unknown')
  return (
    <>
      <p>
        {t(categoryLabel[finding.category])} · {t(severityLabel[finding.severity])} ·{' '}
        <FindingImpact impact={finding.impact} />
      </p>
      <dl className={s.fields}>
        <div className={s.field}>
          <dt className={s.label}>{t('monitor.trigger')}</dt>
          <dd className={s.value}>{finding.reason}</dd>
        </div>
        <div className={s.field}>
          <dt className={s.label}>{t('monitor.summary')}</dt>
          <dd className={s.value}>
            {finding.evaluationStatus
              ? t(evaluationLabels[finding.evaluationStatus])
              : t('monitor.detectionUnknown')}
          </dd>
        </div>
        <div className={s.field}>
          <dt className={s.label}>{t('monitor.active')}</dt>
          <dd className={s.value}>{t(finding.active ? 'monitor.active' : 'monitor.inactive')}</dd>
        </div>
        <div className={s.field}>
          <dt className={s.label}>{t('monitor.disposition')}</dt>
          <dd className={s.value}>{t(statusLabels[finding.status])}</dd>
        </div>
        <div className={s.field}>
          <dt className={s.label}>{t('monitor.firstSeen')}</dt>
          <dd className={s.value}>{time(finding.firstSeenAt)}</dd>
        </div>
        <div className={s.field}>
          <dt className={s.label}>{t('monitor.lastSeen')}</dt>
          <dd className={s.value}>{time(finding.lastSeenAt)}</dd>
        </div>
        <div className={s.field}>
          <dt className={s.label}>{t('monitor.sampleCount')}</dt>
          <dd className={s.value}>
            {finding.sampleCount == null
              ? t('monitor.unknown')
              : Intl.NumberFormat(locale).format(finding.sampleCount)}
          </dd>
        </div>
        <div className={s.field}>
          <dt className={s.label}>{t('monitor.lastConfirmed')}</dt>
          <dd className={s.value}>{time(finding.lastConfirmedAt)}</dd>
        </div>
      </dl>
      {suggestionLabel[finding.category] && (
        <p className={s.muted}>{t(suggestionLabel[finding.category]!)}</p>
      )}
    </>
  )
}
