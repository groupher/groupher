import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'
import CopyButton from '~/ui/Buttons/CopyButton'

import RecordTabs from './RecordTabs'
import useSalon from './salon/panel'
import type { ObservationRecord } from './sources'

export default function LogRecordDetails({
  record,
  tab = 'overview',
  onTab,
  onRelated,
}: {
  record: Extract<ObservationRecord, { eventId: string }>
  tab?: string
  onTab: (tab: string) => void
  onRelated?: (id: string) => void
}) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const related = 'relatedEvents' in record ? record.relatedEvents : undefined
  const inputs = 'inputs' in record ? record.inputs : undefined
  const raw = Object.fromEntries(
    Object.entries(record).filter(
      ([key]) => !['relatedEvents', 'inputs', '__typename'].includes(key),
    ),
  )
  return (
    <>
      <RecordTabs value={tab} onChange={onTab} />
      {tab === 'overview' && (
        <>
          <div className={s.identity}>
            {record.eventId}
            <CopyButton value={record.eventId} label={`${t('ui.copy')} ${t('monitor.eventId')}`} />
          </div>
          <dl className={s.fields}>
            <div className={s.field}>
              <dt className={s.label}>{t('logger.event')}</dt>
              <dd className={s.value}>{record.event}</dd>
            </div>
            <div className={s.field}>
              <dt className={s.label}>{t('mcp_insights.result')}</dt>
              <dd className={s.value}>{record.outcome}</dd>
            </div>
            <div className={s.field}>
              <dt className={s.label}>{t('logger.component')}</dt>
              <dd className={s.value}>{record.component}</dd>
            </div>
            {record.errorCode && (
              <div className={s.field}>
                <dt className={s.label}>{t('mcp_insights.error_code')}</dt>
                <dd className={s.value}>{record.errorCode}</dd>
              </div>
            )}
          </dl>
          {record.event === 'ticket_projection.failed' && (
            <p>{t('monitor.ticketProjectionFailed')}</p>
          )}
          <p className={s.muted}>
            <time dateTime={record.occurredAt}>
              {new Date(record.occurredAt).toLocaleString(locale)}
            </time>
          </p>
          {record.requestId && (
            <div className={s.identity}>
              {t('monitor.requestId')} · {record.requestId}
              <CopyButton
                value={record.requestId}
                label={`${t('ui.copy')} ${t('monitor.requestId')}`}
              />
            </div>
          )}
        </>
      )}
      {tab === 'raw' && <pre className={s.raw}>{JSON.stringify(raw, null, 2)}</pre>}
      {tab === 'related' && (
        <div className={s.related}>
          {related
            ?.filter((item) => item && item.eventId !== record.eventId)
            .map(
              (item) =>
                item && (
                  <Button
                    key={item.eventId}
                    ghost
                    noBorder
                    width='w-full'
                    className={s.row}
                    onClick={() => onRelated?.(item.eventId)}
                  >
                    {item.event} · {item.outcome} ›
                  </Button>
                ),
            )}
          {inputs?.map(
            (item, index) =>
              item && (
                <p className={s.muted} key={index}>
                  {t('logger.ticket')} · {item.ticketId ?? item.operationRef}
                </p>
              ),
          )}
          {!related?.length && !inputs?.length && (
            <p className={s.muted}>{t('monitor.emptyRelated')}</p>
          )}
        </div>
      )}
    </>
  )
}
