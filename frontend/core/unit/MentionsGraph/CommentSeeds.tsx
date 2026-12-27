import { useInfiniteQuery, useQueryClient } from '@tanstack/react-query'
import { useEffect } from 'react'

import { MENTIONS_GRAPH_CONTENT_CHANGE } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import { mentionsGraphQueries, type MentionsGraphFocus } from '~/query/mentionsGraph'
import useAccount from '~/stores/account/hooks'

type Props = {
  community: string
  focus: MentionsGraphFocus
  onSelect: (focus: MentionsGraphFocus) => void
}

export default function CommentSeeds({ community, focus, onSelect }: Props) {
  const { t } = useTrans()
  const client = useQueryClient()
  const { accountScope } = useAccount()
  const options = mentionsGraphQueries.articleComments(accountScope, community, focus)
  const query = useInfiniteQuery(options)
  const verified = query.isFetchedAfterMount && !query.isRefetching && !query.isError
  const comments = verified ? (query.data?.pages.flatMap((page) => page.comments) ?? []) : []

  useEffect(() => {
    const refresh = () => {
      void client.resetQueries({ queryKey: options.queryKey, exact: true })
    }
    window.addEventListener(MENTIONS_GRAPH_CONTENT_CHANGE, refresh)
    return () => window.removeEventListener(MENTIONS_GRAPH_CONTENT_CHANGE, refresh)
  }, [client, accountScope, community, focus])

  if (query.isError) {
    return (
      <div className='py-3'>
        <p role='status' className='text-digest text-sm'>
          {t('mentions_graph.comments.failed')}
        </p>
        <button
          type='button'
          className='text-accent mt-2 text-sm hover:underline'
          onClick={() => void query.refetch()}
        >
          {t('mentions_graph.retry')}
        </button>
      </div>
    )
  }

  if (query.isPending || !verified) {
    return (
      <p role='status' className='text-digest py-3 text-sm'>
        {t('mentions_graph.comments.loading')}
      </p>
    )
  }

  return (
    <div className='mt-3'>
      {comments.length === 0 ? (
        <p className='text-digest py-2 text-sm'>{t('mentions_graph.comments.empty')}</p>
      ) : (
        <ul className='space-y-2'>
          {comments.map((comment) => (
            <li key={`${comment.articleInnerId}:${comment.commentInnerId}`}>
              <button
                type='button'
                className='text-accent text-left text-sm hover:underline'
                onClick={() => onSelect(comment)}
              >
                {t('mentions_graph.comments.item', { id: comment.commentInnerId ?? '' })}
              </button>
            </li>
          ))}
        </ul>
      )}
      {query.hasNextPage && (
        <button
          type='button'
          className='text-accent mt-3 text-sm hover:underline'
          disabled={query.isFetchingNextPage}
          onClick={() => void query.fetchNextPage()}
        >
          {query.isFetchingNextPage
            ? t('mentions_graph.comments.loading')
            : t('mentions_graph.comments.more')}
        </button>
      )}
    </div>
  )
}
