import { useQuery, useQueryClient } from '@tanstack/react-query'
import { useMemo } from 'react'

import { THREAD } from '~/const/thread'
import { EMPTY_PAGED_ARTICLES } from '~/const/utils'
import usePagiPosition from '~/hooks/usePagiPosition'
import { toEffectivePagiConfig } from '~/lib/pagination/params'
import { Q } from '~/query'
import { articlePathKey } from '~/query/articlePath'
import type { TPagedArticleViewModels, TArticleViewerState } from '~/spec'
import useCommunity from '~/stores/community/hooks'
import useDsb from '~/stores/dsb/hooks'

type TArticleThread = 'changelog' | 'post'

/** Exposes cms articles state and actions through the shared React hook boundary. */
export default function useCmsArticles(type: TArticleThread) {
  const queryClient = useQueryClient()
  const { slug: community } = useCommunity()
  const config = {
    ...toEffectivePagiConfig(useDsb()),
    api: 'offset' as const,
    mode: 'PAGE' as const,
  }
  const position = usePagiPosition(`${community}:${type}:${config.revision}`, config.defaultSize)
  const filter = {
    page: position.request.api === 'offset' ? position.request.page : 1,
    size: config.defaultSize,
    community,
  }
  const postsQuery = useQuery({
    ...Q.article.posts(filter, config),
    enabled: type === 'post',
  })
  const changelogsQuery = useQuery({
    ...Q.article.changelogs(filter, config),
    enabled: type === 'changelog',
  })
  const query = type === 'post' ? postsQuery : changelogsQuery
  const thread = type === 'post' ? THREAD.POST : THREAD.CHANGELOG
  const statsQuery = useQuery(
    Q.article.statsBatch(
      queryClient,
      community,
      thread,
      (query.data?.entries || []).flatMap((article) =>
        article.innerId === undefined ? [] : [article.innerId],
      ),
    ),
  )
  const pagedArticles = useMemo(() => {
    const page = query.data || EMPTY_PAGED_ARTICLES
    const stats = new Map<string, NonNullable<typeof statsQuery.data>[number]>()

    for (const stat of statsQuery.data || []) stats.set(String(stat.innerId), stat)

    return {
      ...page,
      entries: page.entries.map((article) => {
        const stat = stats.get(String(article.innerId))
        const articleKey = articlePathKey({
          community,
          thread,
          innerId: String(article.innerId),
        })
        const viewerState: TArticleViewerState = { articleKey }
        return { content: article, stats: stat || null, viewerState }
      }),
    }
  }, [community, query.data, statsQuery.data, thread])

  return {
    setPage: position.setPage,
    loading: (!query.data || statsQuery.isFetching) && query.isFetching,
    pagedArticles: pagedArticles as TPagedArticleViewModels,
  }
}
