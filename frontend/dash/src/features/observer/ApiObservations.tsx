import { skipToken, useQuery } from '@tanstack/react-query'
import { type SubmitEvent, useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import useAccount from '~/stores/account/hooks'
import { localDay, localDayBoundary, validDay } from '~/unit/ObserverGroups/periods'

import { communityApiEvents, platformApiEvents } from './queries'
import useSalon from './salon'

type RecordType = 'REQUESTS' | 'DECISIONS'

export default function ApiObservations({ community }: { community?: string }) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const { accountScope } = useAccount()
  const [today] = useState(localDay)
  const [params, setParams] = useState<{ recordType: RecordType; day: string; requestId?: string }>(
    {
      recordType: 'REQUESTS',
      day: today,
    },
  )
  const [cursor, setCursor] = useState<string>()
  const filter = {
    recordType: params.recordType,
    after: localDayBoundary(params.day, -6),
    before: localDayBoundary(params.day, 1),
    requestId: params.requestId,
  }
  const query = useQuery({
    queryKey: ['observer', community, accountScope, 'api', filter, cursor],
    queryFn: accountScope
      ? async () => {
          const context = { accountScope }
          return community
            ? (
                await browserGraphQLRequest(
                  communityApiEvents,
                  {
                    community,
                    filter,
                    cursor,
                  },
                  context,
                )
              ).pagedCommunityApiEvents
            : (
                await browserGraphQLRequest(
                  platformApiEvents,
                  {
                    filter,
                    cursor,
                  },
                  context,
                )
              ).pagedPlatformApiEvents
        }
      : skipToken,
  })

  function apply(event: SubmitEvent<HTMLFormElement>) {
    event.preventDefault()
    const form = new FormData(event.currentTarget)
    setParams({
      recordType: form.get('recordType') === 'DECISIONS' ? 'DECISIONS' : 'REQUESTS',
      day: validDay(form.get('day')) ?? today,
      requestId: String(form.get('requestId') ?? '').trim() || undefined,
    })
    setCursor(undefined)
  }

  return (
    <section className={s.section}>
      <form className={s.controls} onSubmit={apply}>
        <label>
          {t('observer.apiSource')}{' '}
          <select className={s.input} name='recordType' defaultValue={params.recordType}>
            <option value='REQUESTS'>{t('observer.apiRequests')}</option>
            <option value='DECISIONS'>{t('observer.apiDecisions')}</option>
          </select>
        </label>
        <label>
          {t('observer.apiWeekEnding')}{' '}
          <input className={s.input} name='day' type='date' defaultValue={today} />
        </label>
        <label>
          {t('logger.httpId')} <input className={s.input} name='requestId' maxLength={128} />
        </label>
        <button type='submit'>{t('mcp_insights.apply')}</button>
      </form>
      {query.isPending && <p>{t('logger.loading')}</p>}
      {query.isError && (
        <button type='button' onClick={() => void query.refetch()}>
          {t('logger.queryError')}
        </button>
      )}
      {query.data && (
        <>
          <p>
            {t(params.recordType === 'REQUESTS' ? 'observer.apiRequests' : 'observer.apiDecisions')}{' '}
            · {Intl.NumberFormat(locale).format(query.data.total)}
          </p>
          <ul className={s.list}>
            {query.data.entries.map((entry, index) => (
              <li key={`${entry.requestId}-${index}`}>
                <details>
                  <summary>
                    <time dateTime={entry.occurredAt}>
                      {new Date(entry.occurredAt).toLocaleString(locale)}
                    </time>
                    {' · '}
                    {entry.status
                      ? `HTTP ${entry.status}`
                      : [entry.result, entry.action].filter(Boolean).join(' · ')}
                    {entry.requestId && ` · ${entry.requestId}`}
                  </summary>
                  <pre className={s.raw}>{JSON.stringify(entry, null, 2)}</pre>
                </details>
              </li>
            ))}
          </ul>
          {!query.data.total && <p>{t('logger.empty')}</p>}
          {(cursor || query.data.hasNextPage) && (
            <div className={s.buttons}>
              <button type='button' disabled={!cursor} onClick={() => setCursor(undefined)}>
                {t('logger.first')}
              </button>
              <button
                type='button'
                disabled={!query.data.hasNextPage}
                onClick={() => setCursor(query.data?.endCursor ?? undefined)}
              >
                {t('logger.next')}
              </button>
            </div>
          )}
        </>
      )}
    </section>
  )
}
