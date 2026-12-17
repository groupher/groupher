import type { VariablesOf } from '@graphql-typed-document-node/core'
import { useQuery } from '@tanstack/react-query'
import { useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import { communityLog } from '~/schemas/pages/logger'
import useAccount from '~/stores/account/hooks'

type TProps = VariablesOf<typeof communityLog> & { title: string }
export default function Detail({ title, ...variables }: TProps) {
  const { t } = useTrans()
  const { accountScope } = useAccount()
  const [open, setOpen] = useState(false)
  const query = useQuery({
    queryKey: ['community-logger', accountScope, 'detail', variables],
    queryFn: () => {
      if (!accountScope) throw new Error('Account context required for log reads')
      return browserGraphQLRequest(communityLog, variables, { accountScope })
    },
    enabled: open && !!accountScope,
  })
  const event = query.data?.communityLog
  return (
    <details onToggle={(e) => setOpen(e.currentTarget.open)}>
      <summary role='button' aria-expanded={open}>
        {title}
      </summary>
      {query.isPending ? (
        <p>{t('logger.loadingDetail')}</p>
      ) : query.isError ? (
        <button type='button' onClick={() => query.refetch()}>
          {t('logger.detailError')}
        </button>
      ) : !event ? (
        <p>{t('logger.invisible')}</p>
      ) : (
        <div>
          <h3 className='font-medium'>{t('observer.overview')}</h3>
          <p>
            {event.outcome} · {t('logger.httpId')} {event.httpRequestId}
          </p>
          <p>
            {t('logger.operation')} {event.operationRef} · {t('logger.jobId')} {event.jobId} ·{' '}
            {t('logger.attempt')} {event.attempt}
          </p>
          <details>
            <summary>{t('observer.raw')}</summary>
            <pre className='overflow-x-auto text-xs'>
              {JSON.stringify(
                Object.fromEntries(
                  Object.entries(event).filter(
                    ([key, value]) =>
                      !['relatedEvents', 'inputs', '__typename'].includes(key) && value != null,
                  ),
                ),
                null,
                2,
              )}
            </pre>
          </details>
          {event.relatedEvents?.length || event.inputs?.length ? (
            <details>
              <summary>{t('observer.related')}</summary>
              {event.relatedEvents?.map(
                (item) =>
                  item && (
                    <p key={item.eventId}>
                      {item.occurredAt} · {item.event} · {item.phase} · {item.durationMs ?? '—'} ms
                      · {item.errorCode}
                    </p>
                  ),
              )}
              {event.inputs?.map(
                (item) =>
                  item && (
                    <p key={`${item.changeId}-${item.ticketId}`}>
                      {t('logger.intent')} {item.changeId} · {t('logger.ticket')} {item.ticketId}
                    </p>
                  ),
              )}
            </details>
          ) : null}
        </div>
      )}
    </details>
  )
}
