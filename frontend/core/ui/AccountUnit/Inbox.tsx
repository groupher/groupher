import { useInfiniteQuery, useQuery, useQueryClient } from '@tanstack/react-query'
import { useEffect, useId, useState } from 'react'

import useTrans from '~/hooks/useTrans'
import { confirmInbox, confirmInboxStream, inboxPage, inboxSummary } from '~/query/inbox'
import type { TTransKey } from '~/spec'
import useAccountRequest from '~/stores/account/useAccountRequest'
import Modal from '~/ui/Modal'

import useSalon from './salon/inbox'

const activities: ReadonlyMap<string, TTransKey> = new Map([
  ['comment', 'inbox.comment'],
  ['reply', 'inbox.reply'],
  ['follow', 'inbox.follow'],
  ['upvote', 'inbox.upvote'],
  ['collect', 'inbox.collect'],
])

export default function Inbox({ scope, onClose }: { scope: string; onClose: () => void }) {
  const { t, locale } = useTrans()
  const s = useSalon()
  const title = useId()
  const accountRequest = useAccountRequest()
  const client = useQueryClient()
  const [stream, setStream] = useState<'MENTION' | 'NOTIFICATION'>('NOTIFICATION')
  const [busy, setBusy] = useState(false)
  const [pending, setPending] = useState(false)
  const [failed, setFailed] = useState(false)
  const summary = useQuery({ ...inboxSummary(scope), enabled: !!scope })
  const list = useInfiniteQuery(inboxPage(scope, stream, 20))
  const entries = new Map(
    list.data?.pages.flatMap((page) => page.entries.map((entry) => [entry.id, entry] as const)),
  )
  const operationKey = JSON.stringify(['inbox', scope, stream])
  useEffect(() => {
    setFailed(false)
    try {
      setPending(!!sessionStorage.getItem(operationKey))
    } catch {
      setFailed(true)
    }
  }, [operationKey])

  const read = async (reference?: string) => {
    setBusy(true)
    setFailed(false)
    try {
      const account = accountRequest()
      if (account.accountScope !== scope) return
      if (reference) {
        await confirmInbox(client, scope, reference, account.signal)
      } else {
        const operation = sessionStorage.getItem(operationKey) ?? crypto.randomUUID()
        sessionStorage.setItem(operationKey, operation)
        setPending(true)
        const result = await confirmInboxStream(client, scope, stream, operation, account.signal)
        setPending(result.state !== 'COMPLETE')
        if (result.state === 'COMPLETE') sessionStorage.removeItem(operationKey)
      }
    } catch {
      setFailed(true)
    } finally {
      setBusy(false)
    }
  }

  return (
    <Modal show onClose={onClose} width='min(28rem, calc(100vw - 2rem))' showCloseBtn>
      <section className={s.panel} aria-labelledby={title}>
        <h2 id={title} className={s.title}>
          {t('inbox.title')}
        </h2>
        <div className={s.actions}>
          {(['NOTIFICATION', 'MENTION'] as const).map((type) => {
            const notification = type === 'NOTIFICATION'
            const count = notification
              ? summary.data?.unreadNotificationsCount
              : summary.data?.unreadMentionsCount
            return (
              <button
                key={type}
                type='button'
                aria-pressed={stream === type}
                className={stream === type ? s.button + ' ' + s.active : s.button}
                disabled={busy}
                onClick={() => setStream(type)}
              >
                {t(notification ? 'inbox.notifications' : 'inbox.mentions')} {count}
              </button>
            )
          })}
        </div>
        <button type='button' className={s.button} disabled={busy} onClick={() => read()}>
          {t(pending ? 'inbox.resume' : 'inbox.all')}
        </button>
        {(failed || list.isError || summary.isError) && (
          <p role='alert' className={s.error}>
            {t('inbox.error')}
          </p>
        )}
        <div role='status' className={s.status}>
          {busy || list.isFetching
            ? t('inbox.loading')
            : list.hasNextPage && !entries.size
              ? t('inbox.scanning')
              : list.isSuccess && !entries.size
                ? t('inbox.empty')
                : null}
        </div>
        <ul className={s.list} aria-busy={list.isFetching} tabIndex={0} aria-labelledby={title}>
          {Array.from(entries.values(), (entry) => {
            const label = t(
              activities.get(entry.activityType ?? '') ??
                (stream === 'MENTION' ? 'inbox.mentions' : 'inbox.notification'),
            )
            const time = new Date(entry.activityAt).toLocaleString(locale)
            const reference = entry.readRef
            return (
              <li key={entry.id} className={s.row}>
                <div className={s.label}>
                  <span>
                    {label} · {entry.actorCount} {t('inbox.actors')}
                  </span>
                  <time className={s.time} dateTime={entry.activityAt}>
                    {time}
                  </time>
                </div>
                {entry.read
                  ? t('inbox.read')
                  : reference && (
                      <button
                        type='button'
                        className={s.button}
                        disabled={busy}
                        aria-label={t('inbox.mark') + ' ' + label + ' ' + time}
                        onClick={() => read(reference)}
                      >
                        {t('inbox.mark')}
                      </button>
                    )}
              </li>
            )
          })}
        </ul>
        {list.hasNextPage && (
          <button
            type='button'
            className={s.button}
            disabled={list.isFetching || busy}
            onClick={() => list.fetchNextPage()}
          >
            {t('inbox.more')}
          </button>
        )}
      </section>
    </Modal>
  )
}
