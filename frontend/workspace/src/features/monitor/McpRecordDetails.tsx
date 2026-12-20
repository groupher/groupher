import useTrans from '~/hooks/useTrans'
import CopyButton from '~/ui/Buttons/CopyButton'

import RecordTabs from './RecordTabs'
import useSalon from './salon/panel'
import type { ObservationRecord } from './sources'

export default function McpRecordDetails({
  record,
  tab = 'overview',
  onTab,
}: {
  record: Extract<ObservationRecord, { callId: string }>
  tab?: string
  onTab: (tab: string) => void
}) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const summary = 'summary' in record ? record.summary : undefined
  const failureField = 'failureField' in record ? record.failureField : undefined
  const resultLabels = {
    success: 'monitor.succeeded',
    rejected: 'monitor.rejected',
    failed: 'monitor.failed',
    unavailable: 'monitor.callUnavailable',
    unknown: 'monitor.unknown',
  } as const
  const result = Object.hasOwn(resultLabels, record.result)
    ? t(resultLabels[record.result as keyof typeof resultLabels])
    : record.result
  const fields = [
    [t('mcp_insights.tool'), record.tool],
    [t('mcp_insights.result'), result],
    [t('mcp_insights.stage'), record.failureStage],
    [t('mcp_insights.error_code'), record.errorCode],
    [t('monitor.parameter'), failureField],
  ]
  return (
    <>
      <RecordTabs value={tab} onChange={onTab} />
      {tab === 'overview' && (
        <>
          <div className={s.identity}>
            {record.callId}
            <CopyButton
              value={record.callId}
              label={`${t('ui.copy')} ${t('mcp_insights.call_id')}`}
            />
          </div>
          <dl className={s.fields}>
            {fields.map(([label, value]) => (
              <div key={label} className={s.field}>
                <dt className={s.label}>{label}</dt>
                <dd className={s.value}>{value ?? t('monitor.unknown')}</dd>
              </div>
            ))}
          </dl>
          {summary && (
            <dl className={s.fields}>
              <div className={s.field}>
                <dt className={s.label}>{t('monitor.received')}</dt>
                <dd className={s.value}>{summary.received ?? t('monitor.unknown')}</dd>
              </div>
              <div className={s.field}>
                <dt className={s.label}>{t('monitor.allowedValues')}</dt>
                <dd className={s.value}>{summary.allowed?.join(' · ') || t('monitor.unknown')}</dd>
              </div>
            </dl>
          )}
          <p className={s.muted}>
            <time dateTime={record.occurredAt}>
              {new Date(record.occurredAt).toLocaleString(locale)}
            </time>
          </p>
        </>
      )}
      {tab === 'raw' && <pre className={s.raw}>{JSON.stringify(record, null, 2)}</pre>}
      {tab === 'related' && (
        <div className={s.related}>
          {record.requestId ? (
            <div className={s.identity}>
              {t('monitor.requestId')} · {record.requestId}
              <CopyButton
                value={record.requestId}
                label={`${t('ui.copy')} ${t('monitor.requestId')}`}
              />
            </div>
          ) : (
            <p className={s.muted}>{t('monitor.emptyRelated')}</p>
          )}
        </div>
      )}
    </>
  )
}
