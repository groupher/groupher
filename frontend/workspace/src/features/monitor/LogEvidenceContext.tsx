import useTrans from '~/hooks/useTrans'

import useSalon from './salon/panel'

export default function LogEvidenceContext({
  entry,
}: {
  entry: {
    detectedStatus?: string | null
    currentStatus?: string | null
    recheckedAt?: string | null
  }
}) {
  const s = useSalon()
  const { t, locale } = useTrans()
  return (
    <div className={s.field}>
      <p className={s.muted}>
        {t('monitor.detectedAt')} ·{' '}
        {entry.detectedStatus === 'unknown_impact'
          ? t('monitor.unknownImpact')
          : (entry.detectedStatus ?? t('monitor.unknown'))}
      </p>
      <p className={s.muted}>
        {t('monitor.latestRecord')} · {entry.currentStatus ?? t('monitor.unknown')}
        {entry.recheckedAt
          ? ` · ${t('monitor.recheckedAt')} ${new Date(entry.recheckedAt).toLocaleString(locale)}`
          : ''}
      </p>
    </div>
  )
}
