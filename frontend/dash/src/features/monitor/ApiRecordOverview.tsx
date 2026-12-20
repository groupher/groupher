import useTrans from '~/hooks/useTrans'
import CopyButton from '~/ui/Buttons/CopyButton'

import { apiExecutionLabels as executionLabels, apiStageLabels } from './api-labels'
import useSalon from './salon/panel'
import type { TApiRecord } from './spec'

export default function ApiRecordOverview({ record }: { record: TApiRecord }) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const unknown = t('monitor.unknown')
  const fields =
    record.recordType === 'REQUESTS'
      ? [
          ['HTTP', record.status ?? unknown],
          [
            t('monitor.execution'),
            record.executionStatus ? t(executionLabels[record.executionStatus]) : unknown,
          ],
          [
            t('monitor.duration'),
            record.durationMs == null
              ? unknown
              : `${Intl.NumberFormat(locale).format(record.durationMs)} ms`,
          ],
          [t('monitor.errors'), record.executionErrorCount ?? unknown],
          [t('monitor.rootFields'), record.rootFieldCount ?? unknown],
          [t('monitor.operationType'), record.operationType ?? unknown],
        ]
      : [
          [t('monitor.stage'), record.stage ? t(apiStageLabels[record.stage]) : unknown],
          [
            t('mcp_insights.result'),
            record.result === 'allow'
              ? t('monitor.allowed')
              : record.result === 'deny'
                ? t('monitor.denied')
                : (record.result ?? unknown),
          ],
          [t('monitor.action'), record.action ?? unknown],
          [t('monitor.reason'), record.reason ?? unknown],
        ]
  return (
    <>
      <div className={s.identity}>
        <span>{record.recordId}</span>
        <CopyButton
          value={record.recordId}
          label={`${t('ui.copy')} ${t(record.recordType === 'REQUESTS' ? 'monitor.requestId' : 'monitor.decisionId')}`}
        />
      </div>
      <dl className={s.fields}>
        {fields.map(([label, value]) => (
          <div key={label} className={s.field}>
            <dt className={s.label}>{label}</dt>
            <dd className={s.value}>{value}</dd>
          </div>
        ))}
      </dl>
      <p className={s.muted}>
        <time dateTime={record.occurredAt}>
          {new Date(record.occurredAt).toLocaleString(locale)}
        </time>{' '}
        · {Intl.DateTimeFormat().resolvedOptions().timeZone}
      </p>
      {record.completedAt && (
        <p className={s.muted}>
          {t('monitor.completedAt')} ·{' '}
          <time dateTime={record.completedAt}>
            {new Date(record.completedAt).toLocaleString(locale)}
          </time>
        </p>
      )}
      {record.requestId && record.requestId !== record.recordId && (
        <div className={s.identity}>
          <span>
            {t('monitor.requestId')} · {record.requestId}
          </span>
          <CopyButton
            value={record.requestId}
            label={`${t('ui.copy')} ${t('monitor.requestId')}`}
          />
        </div>
      )}
    </>
  )
}
