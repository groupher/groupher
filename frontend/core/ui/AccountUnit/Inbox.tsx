import { useInfiniteQuery, useQuery, useQueryClient } from '@tanstack/react-query'
import { useEffect, useId, useState } from 'react'

import useTrans from '~/hooks/useTrans'
import {
  confirmInbox,
  confirmInboxStream,
  inboxPage,
  inboxSummary,
  resetInbox,
} from '~/query/inbox'
import { inboxOperationKey } from '~/query/inboxOperation'
import type { TTransKey } from '~/spec'
import useAccountRequest from '~/stores/account/useAccountRequest'
import Modal from '~/ui/Modal'

import DirectSettings from './DirectSettings'
import EmailSettings from './EmailSettings'
import InboxDetail from './InboxDetail'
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
  const [settings, setSettings] = useState(false)
  const [busy, setBusy] = useState(false)
  const [expanded, setExpanded] = useState<string | null>(null)
  const [pending, setPending] = useState(false)
  const [failed, setFailed] = useState(false)
  const [partial, setPartial] = useState<number | null>(null)
  const summary = useQuery({ ...inboxSummary(scope), enabled: !!scope })
  const list = useInfiniteQuery(inboxPage(scope, stream, 20))
  const visible = list.isSuccess && !list.isPaused && (!list.isFetching || list.isFetchingNextPage)
  const entries = new Map(
    (visible ? list.data.pages : []).flatMap((page) =>
      page.entries.map((entry) => [entry.id, entry] as const),
    ),
  )
  const operationKey = inboxOperationKey(scope, stream)
  useEffect(() => {
    setExpanded(null)
    setFailed(false)
    setPartial(null)
    try {
      setPending(!!sessionStorage.getItem(operationKey))
    } catch {
      setFailed(true)
    }
  }, [operationKey])

  const read = async (reference?: string) => {
    setBusy(true)
    setFailed(false)
    setPartial(null)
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
        if (account.signal.aborted) return
        setPending(result.state === 'PENDING')
        if (result.state !== 'PENDING') sessionStorage.removeItem(operationKey)
        if (result.state === 'PARTIAL') setPartial(result.affectedCount)
      }
    } catch {
      setFailed(true)
      await resetInbox(client, scope)
    } finally {
      setBusy(false)
    }
  }

  const retry = async () => {
    setFailed(false)
    await resetInbox(client, scope)
  }

  return (
    <Modal show onClose={onClose} width='min(28rem, calc(100vw - 2rem))' showCloseBtn>
      <section className={s.panel} aria-labelledby={title}>
        <h2 id={title} className={s.title}>
          {t('inbox.title')}
        </h2>
        <button
          type='button'
          className={s.button}
          disabled={busy}
          aria-expanded={settings}
          onClick={() => setSettings(!settings)}
        >
          {t('inbox.settings')}
        </button>
        {settings && (
          <>
            <DirectSettings scope={scope} />
            <EmailSettings scope={scope} />
          </>
        )}
        <div className={s.actions}>
          {(['NOTIFICATION', 'MENTION'] as const).map((type) => {
            const notification = type === 'NOTIFICATION'
            const count =
              summary.isSuccess && !summary.isPaused && !summary.isFetching
                ? notification
                  ? summary.data.unreadNotificationsCount
                  : summary.data.unreadMentionsCount
                : null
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
        <button
          type='button'
          className={s.button}
          disabled={busy || list.isPaused || (!pending && (list.isError || list.isFetching))}
          onClick={() => read()}
        >
          {t(pending ? 'inbox.resume' : 'inbox.all')}
        </button>
        {(failed || list.isError || list.isPaused || summary.isError || summary.isPaused) && (
          <div role='alert' className={s.error}>
            {t('inbox.error')}
            <button type='button' className={s.button} onClick={retry}>
              {t('inbox.retry')}
            </button>
          </div>
        )}
        <div role='status' className={s.status}>
          {busy || list.isFetching
            ? t('inbox.loading')
            : partial !== null
              ? t('inbox.partial', { count: partial })
              : visible && list.hasNextPage && !entries.size
                ? t('inbox.scanning')
                : visible && !entries.size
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
                  <button
                    type='button'
                    className={s.detailButton}
                    aria-expanded={expanded === entry.id}
                    onClick={() => setExpanded(expanded === entry.id ? null : entry.id)}
                  >
                    {label} · {entry.actorCount} {t('inbox.actors')}
                  </button>
                  <time className={s.time} dateTime={entry.activityAt}>
                    {time}
                  </time>
                  {expanded === entry.id && <InboxDetail scope={scope} id={entry.id} />}
                </div>
                {entry.read ? (
                  <span>{t('inbox.read')}</span>
                ) : (
                  reference && (
                    <button
                      type='button'
                      className={s.button}
                      disabled={busy}
                      aria-label={t('inbox.mark') + ' ' + label + ' ' + time}
                      onClick={() => read(reference)}
                    >
                      {t('inbox.mark')}
                    </button>
                  )
                )}
              </li>
            )
          })}
        </ul>
        {visible && list.hasNextPage && (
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
