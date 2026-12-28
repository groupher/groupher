import { infiniteQueryOptions } from '@tanstack/react-query'

import { browserGraphQLRequest } from '~/graphql/client'
import { searchOwnedArticles } from '~/schemas/pages/search'
import type { TArticleThread } from '~/spec'

/** 按账号、社区、线程和搜索词隔离结果，使用服务端游标续查文章。 */
export const articleSearch = (
  communityRef: string,
  thread: TArticleThread,
  text: string,
  accountScope: string | null,
) =>
  infiniteQueryOptions({
    queryKey: ['articleSearch', accountScope, communityRef, thread, text],
    enabled: Boolean(text && communityRef),
    initialPageParam: null as string | null,
    retry: false,
    gcTime: 0,
    queryFn: async ({ pageParam, signal }) => {
      const data = await browserGraphQLRequest(
        searchOwnedArticles,
        { communityRef, thread, text, pagi: { cursor: { first: 20, after: pageParam } } },
        { signal, accountScope: accountScope ?? undefined },
      )
      if (!data.searchOwnedArticles) throw new Error('Search unavailable')
      return data.searchOwnedArticles
    },
    getNextPageParam: (page) => (page.hasNextPage ? page.endCursor : null),
  })
