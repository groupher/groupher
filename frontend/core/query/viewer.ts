/**
 * Owns viewer-scoped query options and precise cache updates for private read state.
 *
 *   Article/Comment paths + accountScope
 *     -> private GraphQL batch query
 *     -> path-keyed viewer maps
 *     -> mutation patch / hook composition
 *
 * ViewTracker-owned `viewerHasViewed` and Interactions-owned relation fields remain separate query
 * owners. None of these values enter public SSR hydration or Article content responses.
 */
import { queryOptions, type QueryClient } from '@tanstack/react-query'

import { graphql } from '~/graphql/authoring'
import { browserGraphQLRequest } from '~/graphql/client'
import { nextCommentObservation, type TCommentViewerStates } from '~/lib/commentViewerState'
import type { ArticlePathInput } from '~/lib/graphql/generated/graphql'
import { sessionState } from '~/schemas/pages/user'
import type { TArticleViewerState, TCommentsState, TThread } from '~/spec'
import commentsSchema from '~/unit/Comments/schema'

import { articlePathKey, type TArticlePath } from './articlePath'
import { markStale } from './invalidation'
import { viewerQueryKeys } from './key'

const articleViewerStates = graphql(`
  "Reads current viewer state for up to 100 canonical Article paths; anonymous requests return an empty list"
  query ArticleViewerStates($paths: [ArticlePathInput!]!) {
    articleViewerStates(paths: $paths) {
      community
      thread
      innerId
      viewerHasViewed
    }
  }
`)

const articleInteractionStates = graphql(`
  "Reads the current private Article interaction projection for confirmed-write reconciliation"
  query ArticleInteractionStates($paths: [ArticlePathInput!]!) {
    articleInteractionStates(paths: $paths) {
      community
      thread
      innerId
      interactionRevision
      viewerHasUpvoted
      publishedUpvotesCount
      publishedViewerHasUpvoted
      viewerHasCollected
      collectRevision
      publishedCollectsCount
      publishedViewerHasCollected
      emotionStates {
        type
        revision
        publishedCount
        viewerHasReacted
        publishedViewerHasReacted
      }
      viewerEmotion
    }
  }
`)

const commentViewerStates = graphql(`
  "Reads current viewer state for up to 100 canonical Comment references; anonymous requests return an empty list"
  query CommentViewerStates($article: ArticlePathInput!, $commentInnerIds: [ID!]!) {
    commentViewerStates(article: $article, commentInnerIds: $commentInnerIds) {
      innerId
      viewerHasUpvoted
      publishedUpvotesCount
      publishedViewerHasUpvoted
      emotions {
        type
        viewerHasReacted
        publishedCount
        publishedViewerHasReacted
      }
    }
  }
`)

const viewerBatchSize = 100

/**
 * Replaces the private Session snapshot with anonymous state and drops all other viewer caches.
 *
 * The Session key stays mounted so an active observer cannot restore a signed-in SSR seed while
 * logout propagation is still completing.
 */
export const clearViewerSessionCache = (queryClient: QueryClient): void => {
  queryClient.setQueryData(viewerQueryKeys.session(), {
    sessionState: { isValid: false, user: null },
  })
  void queryClient.removeQueries({
    predicate: (cachedQuery) =>
      cachedQuery.queryKey[0] === viewerQueryKeys.all[0] && cachedQuery.queryKey[1] !== 'session',
  })
}

const normalizeArticlePaths = (articles: readonly TArticlePath[]): TArticlePath[] => {
  const paths = new Map<string, TArticlePath>()
  for (const article of articles) {
    const normalized = {
      community: article.community.trim(),
      thread: article.thread,
      innerId: String(article.innerId),
    } satisfies TArticlePath
    paths.set(articlePathKey(normalized), normalized)
  }
  return [...paths.entries()]
    .sort(([left], [right]) => left.localeCompare(right))
    .map(([, article]) => article)
}

const articleStateQueryContains = (queryKey: readonly unknown[], articleKey: string): boolean => {
  const [domain, _accountScope, target, articlePathKeys] = queryKey
  return (
    domain === viewerQueryKeys.all[0] &&
    target === 'article-state' &&
    Array.isArray(articlePathKeys) &&
    articlePathKeys.includes(articleKey)
  )
}

const articleInteractionStateQueryContains = (
  queryKey: readonly unknown[],
  articleKey: string,
): boolean => {
  const [domain, _accountScope, target, articlePathKeys] = queryKey
  return (
    domain === viewerQueryKeys.all[0] &&
    target === 'article-interaction-state' &&
    Array.isArray(articlePathKeys) &&
    articlePathKeys.includes(articleKey)
  )
}

/** Finds loaded private interaction batches for one account that contain the target Article path. */
export const articleInteractionStateQueries = (
  queryClient: QueryClient,
  accountScope: string,
  article: TArticlePath,
) => {
  const articleKey = articlePathKey(article)
  return queryClient
    .getQueryCache()
    .findAll({ queryKey: viewerQueryKeys.articleInteractionStatePrefix(accountScope) })
    .filter((query) => articleInteractionStateQueryContains(query.queryKey, articleKey))
}

const chunk = <T>(values: readonly T[], size: number): T[][] => {
  const chunks: T[][] = []
  for (let index = 0; index < values.length; index += size) {
    chunks.push(values.slice(index, index + size))
  }
  return chunks
}

const toViewerState = (article: {
  community: string
  thread: string
  innerId: string | number
  viewerHasViewed?: boolean | null
}): TArticleViewerState => {
  const key = articlePathKey(article as TArticlePath)
  return {
    articleKey: key,
    viewerHasViewed: article.viewerHasViewed ?? undefined,
  }
}

/** Patches a committed ViewTracker result into every existing viewer batch containing its path. */
export const cacheArticleViewedState = (
  queryClient: QueryClient,
  article: {
    community: string
    thread: string
    innerId: string | number
    viewerHasViewed?: boolean | null
  },
): void => {
  const state = toViewerState(article)

  const queries = queryClient
    .getQueryCache()
    .findAll({ queryKey: viewerQueryKeys.all })
    .filter((query) => articleStateQueryContains(query.queryKey, state.articleKey))

  for (const query of queries) {
    queryClient.setQueryData<Record<string, TArticleViewerState>>(query.queryKey, (current) => ({
      ...current,
      [state.articleKey]: {
        ...current?.[state.articleKey],
        ...state,
      },
    }))
  }
}

const fetchArticleViewerStates = async (
  articles: readonly TArticlePath[],
  signal?: AbortSignal,
): Promise<Record<string, TArticleViewerState>> => {
  const normalized = normalizeArticlePaths(articles)
  const responses = await Promise.all(
    chunk(normalized, viewerBatchSize).map((batch) =>
      browserGraphQLRequest(articleViewerStates, { paths: batch }, { signal }),
    ),
  )
  return Object.fromEntries(
    responses.flatMap((data) =>
      data.articleViewerStates.map((article) => {
        const state = toViewerState(article)
        return [state.articleKey, state] as const
      }),
    ),
  )
}

export type TArticleInteractionState = {
  articleKey: string
  community: string
  thread: string
  innerId: string
  interactionRevision: number
  publishedUpvotesCount: number
  publishedViewerHasUpvoted: boolean
  observedAt: number
  viewerHasUpvoted: boolean
  viewerHasCollected: boolean
  viewerEmotion?: TArticleViewerState['viewerEmotion']
  collectRevision?: number
  publishedCollectsCount?: number
  publishedViewerHasCollected?: boolean
  emotionStates?: TArticleViewerState['emotionStates']
}

let lastInteractionObservation = 0

/** Orders requests and confirmations within the current browser independently of public revisions. */
export const nextArticleInteractionObservation = (): number => {
  lastInteractionObservation = Math.max(Date.now(), lastInteractionObservation + 1)
  return lastInteractionObservation
}

const mergeInteractionState = (
  existing: TArticleInteractionState,
  incoming: TArticleInteractionState,
): TArticleInteractionState => {
  const newerPrivate = existing.observedAt > incoming.observedAt ? existing : incoming
  const newerPair =
    existing.interactionRevision >= incoming.interactionRevision ? existing : incoming
  const newerCollect =
    (existing.collectRevision ?? -1) >= (incoming.collectRevision ?? -1) ? existing : incoming
  const emotionStates = newerPrivate.emotionStates?.map((emotion) => {
    const prior = existing.emotionStates?.find((state) => state.type === emotion.type)
    const next = incoming.emotionStates?.find((state) => state.type === emotion.type)
    const pair = prior && (!next || prior.revision >= next.revision) ? prior : next
    return pair ? { ...pair, viewerHasReacted: emotion.viewerHasReacted } : emotion
  })
  return {
    ...newerPrivate,
    ...(newerCollect.collectRevision === undefined
      ? {}
      : {
          collectRevision: newerCollect.collectRevision,
          publishedCollectsCount: newerCollect.publishedCollectsCount,
          publishedViewerHasCollected: newerCollect.publishedViewerHasCollected,
        }),
    ...(emotionStates ? { emotionStates } : {}),
    interactionRevision: newerPair.interactionRevision,
    publishedUpvotesCount: newerPair.publishedUpvotesCount,
    publishedViewerHasUpvoted: newerPair.publishedViewerHasUpvoted,
  }
}

/**
 * Patches committed private Interaction state without allowing revision regression.
 *
 * Equal-revision public pair disagreement marks the query stale. Newer private observations
 * update independently; missing batches are never created as mutation side effects.
 */
export const cacheArticleInteractionState = (
  queryClient: QueryClient,
  accountScope: string,
  state: TArticleInteractionState,
): void => {
  const queries = queryClient
    .getQueryCache()
    .findAll({ queryKey: viewerQueryKeys.articleInteractionStatePrefix(accountScope) })
    .filter((query) => articleInteractionStateQueryContains(query.queryKey, state.articleKey))

  for (const query of queries) {
    const updatedAt = query.state.dataUpdatedAt
    let conflict = false
    queryClient.setQueryData<Record<string, TArticleInteractionState>>(
      query.queryKey,
      (current) => {
        if (!current?.[state.articleKey]) return current
        const existing = current[state.articleKey]
        conflict =
          existing.interactionRevision === state.interactionRevision &&
          (existing.publishedUpvotesCount !== state.publishedUpvotesCount ||
            existing.publishedViewerHasUpvoted !== state.publishedViewerHasUpvoted)
        return { ...current, [state.articleKey]: mergeInteractionState(existing, state) }
      },
      { updatedAt },
    )
    if (conflict) {
      void markStale(queryClient, query.queryKey)
    }
  }
}

const fetchArticleInteractionStates = async (
  articles: readonly TArticlePath[],
  signal?: AbortSignal,
): Promise<Record<string, TArticleInteractionState>> => {
  const normalized = normalizeArticlePaths(articles)
  const observedAt = nextArticleInteractionObservation()
  const responses = await Promise.all(
    chunk(normalized, viewerBatchSize).map((batch) =>
      browserGraphQLRequest(articleInteractionStates, { paths: batch }, { signal }),
    ),
  )
  return Object.fromEntries(
    responses.flatMap((data) =>
      data.articleInteractionStates.map((article) => {
        const key = articlePathKey(article as TArticlePath)
        return [
          key,
          {
            ...article,
            articleKey: key,
            observedAt,
            innerId: String(article.innerId),
            interactionRevision: article.interactionRevision,
            viewerHasUpvoted: article.viewerHasUpvoted,
            viewerHasCollected: article.viewerHasCollected,
            viewerEmotion: article.viewerEmotion,
          },
        ] as const
      }),
    ),
  )
}

const fetchCommentViewerStates = async (
  article: ArticlePathInput,
  commentInnerIds: readonly string[],
  accountScope: string,
  signal?: AbortSignal,
): Promise<TCommentViewerStates> => {
  const observedAt = nextCommentObservation()
  const normalizedIds = [...new Set(commentInnerIds.map(String))].sort()
  const responses = await Promise.all(
    chunk(normalizedIds, viewerBatchSize).map((ids) =>
      browserGraphQLRequest(
        commentViewerStates,
        {
          article,
          commentInnerIds: ids,
        },
        { signal, accountScope },
      ),
    ),
  )
  const states: TCommentViewerStates = {}
  for (const data of responses) {
    for (const comment of data.commentViewerStates) {
      const emotionFlags: TCommentViewerStates[string]['emotionFlags'] = {}
      const emotionPairs: NonNullable<TCommentViewerStates[string]['emotionPairs']> = {}
      for (const emotion of comment.emotions) {
        if (emotion.type !== 'UPVOTE') {
          emotionFlags[emotion.type] = emotion.viewerHasReacted ?? false
          if (
            typeof emotion.publishedCount === 'number' &&
            typeof emotion.publishedViewerHasReacted === 'boolean'
          )
            emotionPairs[emotion.type] = {
              count: emotion.publishedCount,
              included: emotion.publishedViewerHasReacted,
            }
        }
      }
      states[String(comment.innerId)] = {
        emotionFlags,
        emotionPairs,
        observedAt,
        publishedUpvotesCount: comment.publishedUpvotesCount ?? undefined,
        publishedViewerHasUpvoted: comment.publishedViewerHasUpvoted ?? undefined,
        viewerHasUpvoted: comment.viewerHasUpvoted ?? undefined,
      }
    }
  }
  return states
}

const articleStates = (accountScope: string, articles: readonly TArticlePath[]) => {
  const normalized = normalizeArticlePaths(articles)
  return queryOptions({
    queryKey: viewerQueryKeys.articleStates(accountScope, normalized.map(articlePathKey)),
    queryFn: ({ signal }) => (accountScope ? fetchArticleViewerStates(normalized, signal) : {}),
    enabled: !!accountScope && normalized.length > 0,
    staleTime: 30_000,
  })
}

const articleInteractionStateOptions = (
  accountScope: string,
  articles: readonly TArticlePath[],
) => {
  const normalized = normalizeArticlePaths(articles)
  return queryOptions({
    queryKey: viewerQueryKeys.articleInteractionStates(
      accountScope,
      normalized.map(articlePathKey),
    ),
    queryFn: ({ signal }) => fetchArticleInteractionStates(normalized, signal),
    enabled: !!accountScope && normalized.length > 0,
    structuralSharing: (previous, incoming) => {
      const old = previous as Record<string, TArticleInteractionState> | undefined
      const current = incoming as Record<string, TArticleInteractionState>
      return Object.fromEntries(
        Object.entries(current).map(([key, state]) => [
          key,
          old?.[key] ? mergeInteractionState(old[key], state) : state,
        ]),
      )
    },
    staleTime: 0,
    gcTime: 30_000,
  })
}

const commentStates = (
  accountScope: string,
  article: TArticlePath,
  commentInnerIds: readonly string[],
) => {
  const normalizedArticle = {
    community: article.community.trim(),
    thread: article.thread,
    innerId: String(article.innerId),
  } satisfies TArticlePath
  const articleKeyValue = articlePathKey(normalizedArticle)
  const normalizedIds = [...new Set(commentInnerIds.map(String))].sort()
  return queryOptions({
    queryKey: viewerQueryKeys.commentStates(accountScope, articleKeyValue, normalizedIds),
    queryFn: ({ signal }) =>
      accountScope
        ? fetchCommentViewerStates(normalizedArticle, normalizedIds, accountScope, signal)
        : {},
    enabled: !!accountScope && normalizedIds.length > 0,
    structuralSharing: (previous, incoming) => {
      const old = previous as TCommentViewerStates | undefined
      const next = incoming as TCommentViewerStates
      return Object.fromEntries(
        Object.entries(next).map(([id, state]) => [
          id,
          (old?.[id]?.observedAt || 0) > (state.observedAt || 0) ? old![id] : state,
        ]),
      )
    },
    staleTime: 30_000,
  })
}

const session = () =>
  queryOptions({
    queryKey: viewerQueryKeys.session(),
    queryFn: ({ signal }) => browserGraphQLRequest(sessionState, {}, { signal }),
    staleTime: 30_000,
  })

const commentSummary = (
  accountScope: string,
  community: string,
  thread: TThread,
  innerId: string | number,
) =>
  queryOptions({
    queryKey: viewerQueryKeys.commentSummary(
      accountScope,
      articlePathKey({ community, thread, innerId }),
    ),
    queryFn: async ({ signal }) => {
      const data = await browserGraphQLRequest(
        commentsSchema.commentsState,
        { article: { community, thread, innerId: String(innerId) } },
        { signal },
      )
      return data.commentsState as TCommentsState
    },
    enabled: !!community && !!innerId,
    staleTime: 30_000,
  })

/** Query-option constructors for session, Article private owners, and Comment viewer state. */
export const viewerQueries = {
  session,
  articleStates,
  articleInteractionStates: articleInteractionStateOptions,
  commentStates,
  commentSummary,
}
