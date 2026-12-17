import useTrans from '~/hooks/useTrans'

import useSalon from './salon'
import type { ObservationRecord } from './sources'

const explanations = {
  'ticket_projection.failed': 'observer.ticketProjectionFailed',
  'ticket_projection.published': 'observer.ticketProjectionPublished',
  'ticket_projection.rebuilt': 'observer.ticketProjectionRebuilt',
  'command.committed': 'observer.commandCommitted',
  'command.unknown': 'observer.commandUnknown',
  'command.rolled_back': 'observer.commandRolledBack',
  success: 'observer.callSucceeded',
  rejected: 'observer.callRejected',
  failed: 'observer.callFailed',
  unavailable: 'observer.callUnavailable',
  unknown: 'observer.callUnknown',
} as const

export default function RecordDetails({ record }: { record: ObservationRecord }) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const isLog = 'eventId' in record
  const explanationKey = isLog ? record.event : record.result
  const explanation = Object.hasOwn(explanations, explanationKey)
    ? explanations[explanationKey as keyof typeof explanations]
    : undefined
  const requestId = isLog ? record.httpRequestId : record.requestId
  const detail = isLog
    ? record.outcome
    : [record.result, record.failureStage].filter(Boolean).join(' · ')
  const inputs = 'inputs' in record ? record.inputs : undefined
  const events =
    'relatedEvents' in record
      ? record.relatedEvents?.filter((item) => item && item.eventId !== record.eventId)
      : undefined
  const raw = Object.fromEntries(
    Object.entries(record).filter(
      ([key, value]) => !['relatedEvents', 'inputs', '__typename'].includes(key) && value != null,
    ),
  )

  return (
    <div className='space-y-2'>
      <h4 className='font-medium'>{t('observer.overview')}</h4>
      {explanation && <p>{t(explanation)}</p>}
      <p>
        {t(isLog ? 'logger.event' : 'mcp_insights.tool')} · {isLog ? record.event : record.tool}
      </p>
      <p>
        {t('mcp_insights.result')} · {detail}
      </p>
      <p>
        <time dateTime={record.occurredAt}>
          {new Date(record.occurredAt).toLocaleString(locale)}
        </time>
      </p>
      {record.errorCode && (
        <p>
          {t('mcp_insights.error_code')} · {record.errorCode}
        </p>
      )}
      {requestId && (
        <p>
          {t('logger.httpId')} · {requestId}
        </p>
      )}
      <details>
        <summary>{t('observer.raw')}</summary>
        <pre className={s.raw}>{JSON.stringify(raw, null, 2)}</pre>
      </details>
      {Boolean(events?.length || inputs?.length) && (
        <details>
          <summary>{t('observer.related')}</summary>
          <ul>
            {events?.map(
              (item) =>
                item && (
                  <li key={item.eventId}>
                    {item.event} · {item.outcome}
                  </li>
                ),
            )}
            {inputs?.map(
              (item, index) =>
                item && (
                  <li key={`${item.ticketId}-${item.operationRef}-${index}`}>
                    {t('logger.ticket')} · {item.ticketId ?? item.operationRef}
                  </li>
                ),
            )}
          </ul>
        </details>
      )}
    </div>
  )
}
