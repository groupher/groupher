import useTrans from '~/hooks/useTrans'

import type { TApiEvidence } from './api-finding-source'
import { apiExecutionLabels as executionLabels } from './api-labels'
import useSalon from './salon/panel'

export default function ApiEvidenceContext({ entry }: { entry: TApiEvidence }) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const detected = entry.detectedRecord
  const result = (value: TApiEvidence['detectedRecord']) =>
    value
      ? value.recordType === 'REQUESTS'
        ? `HTTP ${value.status ?? '—'} · ${value.executionStatus ? t(executionLabels[value.executionStatus]) : t('monitor.unknown')}`
        : `${value.action ?? '—'} · ${value.result ?? '—'}`
      : t('monitor.unknown')
  return (
    <div className={s.field}>
      <p className={s.muted}>
        {t('monitor.detectedAt')} · {result(detected)}
        {entry.detectedAt ? ` · ${new Date(entry.detectedAt).toLocaleString(locale)}` : ''}
      </p>
      <p className={s.muted}>
        {t('monitor.latestRecord')} · {result(entry)}
        {entry.recheckedAt
          ? ` · ${t('monitor.recheckedAt')} ${new Date(entry.recheckedAt).toLocaleString(locale)}`
          : ''}
      </p>
    </div>
  )
}
