/**
 * Declares Community host Query options over Core's canonical cache contracts.
 *
 *   route loader/component input
 *     -> communityQueries
 *     -> server function or browser GraphQL request
 *     -> Core Article/query keys + owner-wise structural sharing
 *
 * The host selects transport and hydration policy only; ArticleStats normalization, keys, and merge
 * semantics remain owned by Core.
 */
import { infiniteQueryOptions, type QueryClient, queryOptions } from '@tanstack/react-query'
import { print } from 'graphql'

import { THREAD } from '~/const/thread'
import {
  articlePagiRequest,
  DEFAULT_EFFECTIVE_PAGI_CONFIG,
  firstOffsetPagi,
  toPagiGraphQLInput,
} from '~/lib/pagination/params'
import { articleQueryKeys, graphqlKeys, ticketQueryKeys, ticketQueries } from '~/query'
import {
  ARTICLE_STATS_SNAPSHOT_MAX_AGE_MS,
  articleStatsBatchStructuralSharing,
  articleStatsStructuralSharing,
} from '~/query/articleStats'
import { commentQueries } from '~/query/comment'
import { commentPagiRequest } from '~/query/commentPage'
import { docPublicTree } from '~/schemas/pages/doc'
import type { TEffectivePagiConfig, TPagedArticlesParams, TPagiRequest } from '~/spec'
import type { TArticleStats, TDocPublicTreeQuery, TThread, TArticleThread } from '~/spec'

import {
  loadBlog,
  loadChangelog,
  loadChangelogs,
  loadArticleStats,
  loadComments,
  loadDoc,
  loadDocTree,
  loadKanban,
  loadPost,
  loadTicket,
  loadPostTicketProgress,
  loadPosts,
} from '../server/community'

const toCursorArticlePageRequest = (
  filter: TPagedArticlesParams,
  config: TEffectivePagiConfig,
  after: string | null | undefined,
): TPagiRequest => articlePagiRequest(filter, config, after)

/** Community host query options that preserve Core keys, normalization, and merge policies. */
export const communityQueries = {
  blog: (community: string, innerId: string) =>
    queryOptions({
      queryKey: articleQueryKeys.detail(community, THREAD.BLOG, innerId),
      queryFn: () => loadBlog({ data: { community, innerId } }),
      gcTime: 10 * 60_000,
      meta: { hydration: 'public' },
    }),
  posts: (
    community: string,
    config: TEffectivePagiConfig = DEFAULT_EFFECTIVE_PAGI_CONFIG,
    filter: TPagedArticlesParams = { community },
  ) =>
    queryOptions({
      queryKey: articleQueryKeys.pagiPosts(filter, config, articlePagiRequest(filter, config)),
      queryFn: async () => {
        const page = await loadPosts({
          data: {
            community,
            filter,
            pagi: toPagiGraphQLInput(articlePagiRequest(filter, config)),
          },
        })
        return page
      },
      gcTime: 10 * 60_000,
      meta: { hydration: 'public' },
    }),
  postsInfinite: (
    community: string,
    config: TEffectivePagiConfig = DEFAULT_EFFECTIVE_PAGI_CONFIG,
    filter: TPagedArticlesParams = { community },
  ) =>
    infiniteQueryOptions({
      queryKey: articleQueryKeys.pagiPosts(
        filter,
        config,
        toCursorArticlePageRequest(filter, config, null),
      ),
      initialPageParam: filter.after ?? (null as string | null),
      queryFn: ({ pageParam }) =>
        loadPosts({
          data: {
            community,
            filter,
            pagi: toPagiGraphQLInput(toCursorArticlePageRequest(filter, config, pageParam)),
          },
        }).then((page) => {
          if (!page) throw new Error('Community post page is unavailable.')
          return page
        }),
      getNextPageParam: (lastPage) => {
        if (lastPage.pageInfo.__typename !== 'CursorPageInfo') return undefined
        return lastPage.pageInfo.hasNextPage ? lastPage.pageInfo.endCursor : undefined
      },
      gcTime: 10 * 60_000,
      meta: { hydration: 'public' },
    }),
  post: (community: string, innerId: string) =>
    queryOptions({
      queryKey: articleQueryKeys.detail(community, THREAD.POST, innerId),
      queryFn: () => loadPost({ data: { community, innerId } }),
      gcTime: 10 * 60_000,
      meta: { hydration: 'public' },
    }),
  ticket: (community: string, innerId: number, accountScope?: string) =>
    queryOptions({
      ...ticketQueries.detail(community, innerId, accountScope),
      gcTime: 0,
      refetchOnMount: 'always',
      refetchOnWindowFocus: 'always',
      retry: false,
      ...(accountScope
        ? {}
        : {
            queryFn: ({ signal }) => loadTicket({ data: { community, innerId }, signal }),
          }),
    }),
  postTicketProgress: (community: string, postInnerIds: number[]) =>
    queryOptions({
      queryKey: ticketQueryKeys.postProgress(
        community,
        [...new Set(postInnerIds)].sort((a, b) => a - b),
      ),
      queryFn: () => loadPostTicketProgress({ data: { community, postInnerIds } }),
      gcTime: 10 * 60_000,
      meta: { hydration: 'public' },
    }),
  changelogs: (
    community: string,
    config: TEffectivePagiConfig = DEFAULT_EFFECTIVE_PAGI_CONFIG,
    filter: TPagedArticlesParams = { community },
  ) =>
    queryOptions({
      queryKey: articleQueryKeys.pagiChangelogs(filter, config, articlePagiRequest(filter, config)),
      queryFn: async () => {
        const page = await loadChangelogs({
          data: {
            community,
            filter,
            pagi: toPagiGraphQLInput(articlePagiRequest(filter, config)),
          },
        })
        return page
      },
      gcTime: 10 * 60_000,
      meta: { hydration: 'public' },
    }),
  changelogsInfinite: (
    community: string,
    config: TEffectivePagiConfig = DEFAULT_EFFECTIVE_PAGI_CONFIG,
    filter: TPagedArticlesParams = { community },
  ) =>
    infiniteQueryOptions({
      queryKey: articleQueryKeys.pagiChangelogs(
        filter,
        config,
        toCursorArticlePageRequest(filter, config, null),
      ),
      initialPageParam: filter.after ?? (null as string | null),
      queryFn: ({ pageParam }) =>
        loadChangelogs({
          data: {
            community,
            filter,
            pagi: toPagiGraphQLInput(toCursorArticlePageRequest(filter, config, pageParam)),
          },
        }).then((page) => {
          if (!page) throw new Error('Community changelog page is unavailable.')
          return page
        }),
      getNextPageParam: (lastPage) => {
        if (lastPage.pageInfo.__typename !== 'CursorPageInfo') return undefined
        return lastPage.pageInfo.hasNextPage ? lastPage.pageInfo.endCursor : undefined
      },
      gcTime: 10 * 60_000,
      meta: { hydration: 'public' },
    }),
  changelog: (community: string, innerId: string) =>
    queryOptions({
      queryKey: articleQueryKeys.detail(community, THREAD.CHANGELOG, innerId),
      queryFn: () => loadChangelog({ data: { community, innerId } }),
      gcTime: 10 * 60_000,
      meta: { hydration: 'public' },
    }),
  comments: (
    community: string,
    thread: TArticleThread,
    innerId: string,
    config: TEffectivePagiConfig = DEFAULT_EFFECTIVE_PAGI_CONFIG,
    page = 1,
  ) => {
    const collection = { article: { community, thread, innerId }, mode: 'REPLIES' as const }
    return queryOptions({
      ...commentQueries.page(collection, config, page),
      queryFn: () =>
        loadComments({
          data: { collection, pagi: toPagiGraphQLInput(commentPagiRequest(config, page)) },
        }),
      gcTime: 10 * 60_000,
      meta: { hydration: 'public' },
    })
  },
  commentsInfinite: (
    community: string,
    thread: TArticleThread,
    innerId: string,
    config: TEffectivePagiConfig,
    initialAfter?: string,
  ) => {
    const collection = {
      initialAfter,
      article: { community, thread, innerId },
      mode: 'REPLIES' as const,
    }
    return infiniteQueryOptions({
      ...commentQueries.infinite(collection, config),
      queryFn: ({ pageParam }) =>
        loadComments({
          data: { collection, pagi: toPagiGraphQLInput(commentPagiRequest(config, 1, pageParam)) },
        }),
      gcTime: 10 * 60_000,
      meta: { hydration: 'public' },
    })
  },
  kanban: (community: string, config = DEFAULT_EFFECTIVE_PAGI_CONFIG) =>
    queryOptions({
      queryKey: ticketQueryKeys.kanban(community, 'public', config.defaultSize),
      queryFn: () =>
        loadKanban({
          data: {
            community,
            pagi: firstOffsetPagi(config),
          },
        }),
      gcTime: 10 * 60_000,
      meta: { hydration: 'public' },
    }),
  doc: (community: string, innerId: string) =>
    queryOptions({
      queryKey: articleQueryKeys.detail(community, THREAD.DOC, innerId),
      queryFn: () => loadDoc({ data: { community, innerId, anonymous: true } }),
      gcTime: 10 * 60_000,
      meta: { hydration: 'public' },
    }),
  stats: (
    queryClient: QueryClient,
    community: string,
    thread: TThread,
    innerIds: readonly (string | number)[],
    anonymous = false,
  ) => {
    const queryKey = articleQueryKeys.statsBatch(community, thread, innerIds)
    return queryOptions({
      queryKey,
      queryFn: () =>
        loadArticleStats({
          data: { community, thread, innerIds: innerIds.map(String), anonymous },
        }),
      staleTime: ARTICLE_STATS_SNAPSHOT_MAX_AGE_MS,
      gcTime: anonymous ? ARTICLE_STATS_SNAPSHOT_MAX_AGE_MS : 0,
      meta: { hydration: anonymous ? 'public' : 'private' },
      structuralSharing: articleStatsBatchStructuralSharing(queryClient, queryKey),
    })
  },
  stat: (
    queryClient: QueryClient,
    community: string,
    thread: TThread,
    innerId: string | number,
  ) => {
    const queryKey = articleQueryKeys.stats(community, thread, innerId)
    return queryOptions({
      queryKey,
      queryFn: async () => {
        const stats = await loadArticleStats({
          data: { community, thread, innerIds: [String(innerId)] },
        })
        return stats[0] ?? null
      },
      staleTime: ARTICLE_STATS_SNAPSHOT_MAX_AGE_MS,
      gcTime: 0,
      meta: { hydration: 'private' },
      structuralSharing: (previous, incoming) =>
        incoming
          ? articleStatsStructuralSharing(queryClient, queryKey)(
              previous as TArticleStats | undefined,
              incoming as TArticleStats,
            )
          : null,
    })
  },
}

/** Defines the client cache contract for a community's public Docs tree. */
export const docTreeClientQuery = (community: string, collectionId: string) =>
  queryOptions<TDocPublicTreeQuery>({
    queryKey: graphqlKeys.document(print(docPublicTree), { community, collectionId }),
    queryFn: async () => ({
      docPublicTree: await loadDocTree({ data: { community, collectionId, anonymous: true } }),
    }),
    meta: { hydration: 'public' },
  })
