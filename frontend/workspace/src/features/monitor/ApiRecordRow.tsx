import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'

import { apiExecutionLabels as executionLabels } from './api-labels'
import useSalon from './salon/api'
import type { TApiRecord } from './spec'

export default function ApiRecordRow({
  record,
  onOpen,
}: {
  record: TApiRecord
  onOpen: () => void
}) {
  const s = useSalon()
  const { t, locale } = useTrans()
  return (
    <li data-monitor-focus-id={`record:${record.recordId}`}>
      <Button ghost noBorder width='w-full' className={s.row} onClick={onOpen}>
        <span className={s.rowContent}>
          <span className={s.record}>
            <span className={s.title}>
              {record.recordType === 'REQUESTS'
                ? `HTTP ${record.status ?? '—'} · ${record.executionStatus ? t(executionLabels[record.executionStatus]) : t('monitor.unknown')}`
                : `${record.action ?? record.stage ?? t('monitor.unknown')} · ${record.result === 'allow' ? t('monitor.allowed') : record.result === 'deny' ? t('monitor.denied') : (record.result ?? t('monitor.unknown'))}`}
            </span>
            <span className={s.digest}>{record.requestId ?? record.recordId}</span>
          </span>
          <span className={s.meta}>
            <time dateTime={record.occurredAt}>
              {new Date(record.occurredAt).toLocaleTimeString(locale)}
            </time>
            <span>{record.durationMs == null ? '—' : `${record.durationMs} ms`} ›</span>
          </span>
        </span>
      </Button>
    </li>
  )
}
