import { useInfiniteQuery, useQuery, useQueryClient } from '@tanstack/react-query'
import { useState } from 'react'

import useTrans from '~/hooks/useTrans'
import { confirmInbox, confirmInboxStream, inboxPage, inboxSummary } from '~/query/inbox'
import Modal from '~/ui/Modal'

export default function Inbox({ scope, onClose }: { scope: string; onClose: () => void }) {
  const { t } = useTrans()
  const client = useQueryClient()
  const [stream, setStream] = useState<'MENTION' | 'NOTIFICATION'>('NOTIFICATION')
  const [busy, setBusy] = useState(false)
  const [pending, setPending] = useState<string | null>(null)
  const [failed, setFailed] = useState(false)
  const summary = useQuery({ ...inboxSummary(scope), enabled: !!scope })
  const list = useInfiniteQuery(inboxPage(scope, stream, 20))
  const entries = new Map(
    list.data?.pages.flatMap((page) => page.entries.map((entry) => [entry.id, entry] as const)),
  )
  const operationKey = JSON.stringify(['inbox', scope, stream])
  const read = async (reference?: string) => {
    setBusy(true)
    setFailed(false)
    try {
      if (reference) {
        await confirmInbox(client, scope, reference)
      } else {
        const operation = sessionStorage.getItem(operationKey) ?? crypto.randomUUID()
        sessionStorage.setItem(operationKey, operation)
        const result = await confirmInboxStream(client, scope, stream, operation)
        setPending(result.state === 'COMPLETE' ? null : stream)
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
      <div className='column gap-4 px-6 py-8'>
        <h2 className='text-xl'>{t('inbox.title')}</h2>
        <div className='row gap-4'>
          <button
            type='button'
            aria-pressed={stream === 'NOTIFICATION'}
            disabled={busy}
            onClick={() => setStream('NOTIFICATION')}
          >
            {t('inbox.notifications')} {summary.data?.unreadNotificationsCount}
          </button>
          <button
            type='button'
            aria-pressed={stream === 'MENTION'}
            disabled={busy}
            onClick={() => setStream('MENTION')}
          >
            {t('inbox.mentions')} {summary.data?.unreadMentionsCount}
          </button>
        </div>
        <button type='button' disabled={busy} onClick={() => read()}>
          {t(pending === stream ? 'inbox.resume' : 'inbox.all')}
        </button>
        {(failed || list.isError || summary.isError) && <p role='alert'>{t('inbox.error')}</p>}
        {list.isSuccess && !entries.size && !list.hasNextPage && <p>{t('inbox.empty')}</p>}
        {Array.from(entries.values(), (entry) => (
          <div key={entry.id} className='row justify-between gap-3'>
            <span>
              {entry.activityType || t('inbox.mentions')} · {entry.actorCount} ·{' '}
              {new Date(entry.activityAt).toLocaleString()}
            </span>
            {entry.read
              ? t('inbox.read')
              : entry.readRef && (
                  <button
                    type='button'
                    disabled={busy}
                    onClick={() => read(entry.readRef ?? undefined)}
                  >
                    {t('inbox.mark')}
                  </button>
                )}
          </div>
        ))}
        {list.hasNextPage && (
          <button type='button' disabled={list.isFetching} onClick={() => list.fetchNextPage()}>
            {t('inbox.more')}
          </button>
        )}
      </div>
    </Modal>
  )
}
