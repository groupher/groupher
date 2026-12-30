import { useQuery } from '@tanstack/react-query'
import { useEffect, useState } from 'react'

import type { DocsPublishQueueQuery } from '~/graphql/generated/graphql'
import useTrans from '~/hooks/useTrans'
import { graphqlQueryOptions } from '~/query'
import useAccount from '~/stores/account/hooks'
import S from '~/unit/DsbThread/schema/docs'

import useCollectionId from '../../Editor/collection'
import DiffPane from './DiffPane'
import PreviewPane from './PreviewPane'
import useSalon from './salon'
import type { Comparison, Preview } from './types'
import usePublication from './usePublication'

/** 独立审批人只读取授权队列和发布视图，审批使用已展示的差异版本。 */
export default function QueueReview({ community }: { community: string }) {
  const s = useSalon()
  const { t } = useTrans()
  const { accountScope } = useAccount()
  const collectionId = useCollectionId()
  const [tab, setTab] = useState<'preview' | 'diff'>('preview')
  const { read, cancel, mutate, busy, error, data } = usePublication(community)
  const queue = useQuery({
    ...graphqlQueryOptions<DocsPublishQueueQuery>(
      S.docsPublishQueue,
      { community, collectionId },
      { accountScope },
    ),
    refetchOnMount: 'always',
  })
  const current = queue.data?.docsPublishQueue
  useEffect(() => {
    void read('preview')
    return cancel
  }, [read, cancel])
  const select = (articleId: string) => void read(tab, { articleId, baseline: 'APPROVAL' })
  const refresh = () => {
    void queue.refetch()
    void read(tab, { refresh: true, baseline: 'APPROVAL' })
  }
  const versions =
    data && 'versions' in data && (tab === 'preview' ? 'page' in data : 'members' in data)
      ? data.versions
      : null
  const mismatch =
    versions &&
    current &&
    (versions.queue_revision !== current.revision ||
      versions.approval_policy_revision !== current.approvalPolicyRevision)
  const denied = queue.isError || error || mismatch || (!queue.isFetching && !current)
  const pending = busy || queue.isFetching
  return (
    <section className={s.wrapper}>
      <header className={s.header}>
        {(['preview', 'diff'] as const).map((name) => (
          <button
            type='button'
            key={name}
            aria-pressed={tab === name}
            className={tab === name ? s.active : s.button}
            disabled={busy}
            onClick={() => {
              if (tab === name) return
              setTab(name)
              void queue.refetch()
              void read(name, { baseline: 'APPROVAL' })
            }}
          >
            {t(`dsb.doc.publication.${name}`)}
          </button>
        ))}
        <button type='button' className={s.button} disabled={pending} onClick={refresh}>
          {t('dsb.doc.publication.refresh')}
        </button>
      </header>
      <div className={s.body}>
        {pending && <p role='status'>{t('dsb.doc.publication.loading')}</p>}
        {denied && (
          <p role='alert'>
            {t(
              error === 'dsb.doc.publication.action_failed'
                ? 'dsb.doc.publication.action_failed'
                : 'dsb.doc.publication.changed_or_denied',
            )}
          </p>
        )}
        {!denied && !pending && current && versions && (
          <>
            {tab === 'preview' && <PreviewPane data={data as Preview} onSelect={select} />}
            {tab === 'diff' && (
              <>
                <DiffPane data={data as Comparison} onSelect={select} />
                {current.approvalStatus === 'APPROVED' && (
                  <p role='status'>{t('dsb.doc.queue.approval_approved')}</p>
                )}
                {current.approvalRequired && current.approvalStatus !== 'APPROVED' && (
                  <button
                    type='button'
                    className={s.button}
                    onClick={async () => {
                      if (await mutate('approve', { queueRevision: versions.queue_revision }))
                        refresh()
                    }}
                  >
                    {t('dsb.doc.publication.approve')}
                  </button>
                )}
              </>
            )}
          </>
        )}
      </div>
    </section>
  )
}
