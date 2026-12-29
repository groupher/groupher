import type { ResultOf } from '@graphql-typed-document-node/core'

import useTrans from '~/hooks/useTrans'

import ApiTimeChart from './ApiTimeChart'
import MetricReasons from './MetricReasons'
import type { communityApiStats } from './queries'
import useSalon from './salon/api'

type TStats = NonNullable<ResultOf<typeof communityApiStats>['communityApiStats']>

export default function ApiStatsSummary({ stats }: { stats: TStats }) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const count = Intl.NumberFormat(locale)
  const ratio = Intl.NumberFormat(locale, { style: 'percent', maximumFractionDigits: 2 })
  const rate =
    stats.recordType === 'REQUESTS' ? stats.executionFailureRate : stats.authorizationRate
  const rateValue =
    rate?.state === 'AVAILABLE' && rate.ratioPpm != null
      ? ratio.format(rate.ratioPpm / 1_000_000)
      : '—'
  const values = [
    [
      t(stats.recordType === 'REQUESTS' ? 'monitor.apiRequests' : 'monitor.apiDecisions'),
      count.format(stats.total),
    ],
    [
      t(
        stats.recordType === 'REQUESTS'
          ? 'monitor.executionFailureRate'
          : 'monitor.authorizationRate',
      ),
      rateValue,
    ],
    [
      t('monitor.p95'),
      stats.p95DurationMs == null ? '—' : `${count.format(stats.p95DurationMs)} ms`,
    ],
    [
      t('monitor.errors'),
      stats.executionFailures == null ? '—' : count.format(stats.executionFailures),
    ],
  ]
  return (
    <>
      <dl className={s.metrics}>
        {values.map(([label, value]) => (
          <div key={label} className={s.metric}>
            <dt className={s.metricLabel}>{label}</dt>
            <dd className={s.metricValue}>{value}</dd>
          </div>
        ))}
      </dl>
      <p className={s.note}>
        {t(
          stats.coverage.state === 'COMPLETE'
            ? 'monitor.coverageComplete'
            : stats.coverage.state === 'PARTIAL'
              ? 'monitor.coveragePartial'
              : 'monitor.coverageUnavailable',
        )}
        {rate?.state === 'NO_SAMPLES' ? ` · ${t('monitor.noSamples')}` : ''}
      </p>
      {rate && (
        <p className={s.note}>
          {t('monitor.metricSamples')} · {rate.numerator}/{rate.denominator}
        </p>
      )}
      {stats.coverage.coveredUntil && (
        <p className={s.note}>
          {t('monitor.coveredUntil')} ·{' '}
          {new Date(stats.coverage.coveredUntil).toLocaleString(locale)}
        </p>
      )}
      <MetricReasons reasons={[...stats.coverage.reasons, ...(rate?.reasons ?? [])]} />
      <ApiTimeChart buckets={stats.buckets} />
    </>
  )
}
