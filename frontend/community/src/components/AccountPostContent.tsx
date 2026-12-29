import { useQuery } from '@tanstack/react-query'

import { THREAD } from '~/const/thread'
import { Q } from '~/query'
import ArticleQueryProvider from '~/query/ArticleQueryProvider'
import CommentsStoreProvider from '~/stores/comments/provider'
import ArticleViewer from '~/unit/ArticleView'

import type { AccountPostProps } from './AccountPost'
import NotFound from './NotFound'

export default function AccountPostContent({ community, id, accountScope }: AccountPostProps) {
  const post = useQuery(Q.article.detail(community, THREAD.POST, id, accountScope))
  if (post.isPending) return <div role='status' aria-busy='true' />
  if (post.isError || !post.data) return <NotFound />
  return (
    <ArticleQueryProvider
      community={community}
      innerId={id}
      thread={THREAD.POST}
      accountScope={accountScope}
    >
      <CommentsStoreProvider>
        <ArticleViewer community={community} innerId={Number(id)} thread={THREAD.POST} isFullView />
      </CommentsStoreProvider>
    </ArticleQueryProvider>
  )
}
