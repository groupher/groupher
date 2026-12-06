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
    queryFn: () => browserGraphQLRequest(communityLog, variables),
    enabled: open,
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
          <p>
            {event.outcome} · HTTP {event.httpRequestId}
          </p>
          <p>
            Operation {event.operationRef} · Job {event.jobId} · attempt {event.attempt}
          </p>
          {event.relatedEvents?.map(
            (item) =>
              item && (
                <p key={item.eventId}>
                  {item.occurredAt} · {item.event} · {item.phase} · {item.durationMs ?? '—'} ms ·{' '}
                  {item.errorCode}
                </p>
              ),
          )}
          {event.inputs?.map(
            (item) =>
              item && (
                <p key={`${item.changeId}-${item.ticketId}`}>
                  change {item.changeId} · Ticket {item.ticketId}
                </p>
              ),
          )}
        </div>
      )}
    </details>
  )
}
