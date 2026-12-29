import { useQuery } from '@tanstack/react-query'
import { useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import usePagiPosition from '~/hooks/usePagiPosition'
import useTrans from '~/hooks/useTrans'
import { viewerQueryKeys } from '~/query/key'
import { communityActivity } from '~/schemas/pages/activity'
import type { TTransKey } from '~/spec'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import Pagi from '~/ui/Pagi'

import Portal from '../Portal'
import useSalon from './salon'

export default function Activity() {
  const { t, locale } = useTrans()
  const s = useSalon()
  const { accountScope } = useAccount()
  const { slug } = useCommunity()
  const position = usePagiPosition(`${accountScope}:${slug}`)
  const [timeRange] = useState(() => {
    const now = Date.now()
    return {
      occurredAfter: new Date(now - 7 * 86_400_000).toISOString(),
      occurredBefore: new Date(now).toISOString(),
    }
  })
  const query = useQuery({
    queryKey: [
      ...viewerQueryKeys.all,
      accountScope,
      'community-activity',
      slug,
      timeRange,
      position.input,
    ],
    queryFn: ({ signal }) =>
      browserGraphQLRequest(
        communityActivity,
        {
          community: slug,
          selection: { filter: timeRange },
          pagi: position.input,
        },
        { signal, accountScope: accountScope ?? undefined },
      ),
    enabled: !!accountScope,
  })
  const data = query.data?.communityActivity

  return (
    <div className={s.wrapper}>
      <Portal title={t('dsb.activity.title')} desc={t('dsb.activity.description')} />
      {query.isPending && <p className={s.status}>{t('dsb.activity.loading')}</p>}
      {query.isError && (
        <div className={s.status}>
          <p>{t('dsb.activity.load_error')}</p>
          <button type='button' className={s.retry} onClick={() => void query.refetch()}>
            {t('dsb.activity.retry')}
          </button>
        </div>
      )}
      {data && (
        <>
          {!data.entries.length && <p className={s.status}>{t('dsb.activity.empty')}</p>}
          <div className={s.list}>
            {data.entries.map((event) => {
              const action = t(`dsb.activity.action.${event.action}` as TTransKey)
              return (
                <article className={s.row} key={event.id}>
                  <div className={s.details}>
                    <div className={s.title}>{action === '--' ? event.action : action}</div>
                    <div className={s.description}>
                      {event.actor.nickname || event.actor.login || event.actor.type}
                      {' · '}
                      {event.resource.title || event.resource.type}
                    </div>
                    {event.changedFields.length > 0 && (
                      <div className={s.description}>
                        {t('dsb.activity.changed_fields')}: {event.changedFields.join(', ')}
                      </div>
                    )}
                    {event.rejectionCode && (
                      <div className={s.description}>{event.rejectionCode}</div>
                    )}
                  </div>
                  <div className={s.meta}>
                    <time dateTime={event.occurredAt}>
                      {new Date(event.occurredAt).toLocaleString(locale)}
                    </time>
                    <span>
                      {event.outcome === 'denied'
                        ? t('dsb.activity.outcome_denied')
                        : t('dsb.activity.outcome_allowed')}
                    </span>
                  </div>
                </article>
              )
            })}
          </div>
          <Pagi pageInfo={data.pageInfo} onChange={position.setPage} />
        </>
      )}
    </div>
  )
}
