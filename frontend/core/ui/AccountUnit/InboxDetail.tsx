import { useQuery } from '@tanstack/react-query'

import useTrans from '~/hooks/useTrans'
import { Link } from '~/platform'
import { inboxDetail } from '~/query/inbox'
import type { TTransKey } from '~/spec'

import useSalon from './salon/inbox'

const requestStates: ReadonlyMap<string, TTransKey> = new Map([
  ['pending', 'inbox.requestPending'],
  ['decided', 'inbox.requestDecided'],
  ['cancelled', 'inbox.requestCancelled'],
  ['expired', 'inbox.requestExpired'],
])

export default function InboxDetail({ scope, id }: { scope: string; id: string }) {
  const { t } = useTrans()
  const s = useSalon()
  const detail = useQuery(inboxDetail(scope, id))

  if (detail.isFetching) return <span role='status'>{t('inbox.loading')}</span>
  if (!detail.isSuccess || detail.isPaused || !detail.data) {
    return <span role='alert'>{t('inbox.unavailable')}</span>
  }

  const { actor, title, url, requestStatus } = detail.data
  const state = requestStates.get(requestStatus ?? '')
  return (
    <div className={s.detail}>
      {actor && (
        <span>
          {actor.nickname} · @{actor.login}
        </span>
      )}
      {title && url ? (
        <Link href={url} navigation='document' className={s.detailButton}>
          {title}
        </Link>
      ) : (
        title
      )}
      {state && <span>{t(state)}</span>}
      {!actor && !title && !state && <span>{t('inbox.noDetail')}</span>}
    </div>
  )
}
