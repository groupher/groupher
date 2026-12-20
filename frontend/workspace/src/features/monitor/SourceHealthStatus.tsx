import useTrans from '~/hooks/useTrans'

import { metricReasonLabels } from './metric-reasons'
import useSalon from './salon/overview'
import type { TSourceSummary } from './summary-sources'

export default function SourceHealthStatus({ health }: { health: TSourceSummary['sourceHealth'] }) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const state =
    health.state === 'OBSERVED'
      ? 'monitor.collectionObserved'
      : health.state === 'NOT_OBSERVED'
        ? 'monitor.collectionNotObserved'
        : 'monitor.collectionUnavailable'
  const reason = health.reason?.toUpperCase()
  const reasonLabel =
    reason && Object.hasOwn(metricReasonLabels, reason)
      ? metricReasonLabels[reason as keyof typeof metricReasonLabels]
      : undefined
  return (
    <div className={s.detectors}>
      <p className={s.note}>
        {t(state)} ·{' '}
        {t(health.reportScope === 'CLUSTER' ? 'monitor.scopeCluster' : 'monitor.scopeNode')}
        {!health.verified ? ` · ${t('monitor.collectionUnverified')}` : ''}
      </p>
      {health.observedSince && (
        <p className={s.note}>
          {t('monitor.observedSince')} · {new Date(health.observedSince).toLocaleString(locale)}
        </p>
      )}
      {health.lastFailureAt && (
        <p className={s.note}>
          {t('monitor.lastCollectionFailure')} ·{' '}
          {new Date(health.lastFailureAt).toLocaleString(locale)}
        </p>
      )}
      {health.reason && <p className={s.note}>{reasonLabel ? t(reasonLabel) : health.reason}</p>}
    </div>
  )
}
