/**
 * Reconciles the two independently read owners returned by an Article interaction mutation.
 *
 *   GraphQL mutation payload
 *     -> normalize public ArticleStats
 *     -> normalize private InteractionState
 *     -> patch existing stats and viewer queries independently
 *
 * Public and private revisions may differ because their post-commit readers do not share a database
 * snapshot. This module preserves both revisions and never synthesizes equality between them.
 */
import type { QueryClient } from '@tanstack/react-query'

import { THREAD } from '~/const/thread'
import type { TArticleStats } from '~/spec'

import { articlePathKey, type TArticlePath } from '../../articlePath'
import { articleStatsCache, normalizeArticleStats, sameArticle } from '../../articleStats'
import type { TArticleStatsResponse } from '../../articleStatsNormalize'
import { invalidateExact, markStale } from '../../invalidation'
import { memberPreviewRequests } from '../../memberPreview'
import { isTicketFeedbackQuery } from '../../ticketFeedbackRefresh'
import {
  articleInteractionStateQueries,
  cacheArticleInteractionState,
  nextArticleInteractionObservation,
  type TArticleInteractionState,
} from '../../viewer'
import { clearArticleUpvoteReceipt } from '../articleReceipt'

export type TArticleInteractionResult = {
  previewRequested: boolean
  commandId: string
  articleStats: TArticleStatsResponse
  interactionState: Omit<TArticleInteractionState, 'articleKey' | 'observedAt'>
}

/** Normalizes and patches committed public/private owners while preserving their own revisions. */
export const applyArticleInteractionResult = (
  queryClient: QueryClient,
  accountScope: string | null,
  path: TArticlePath,
  result: TArticleInteractionResult,
): { stats: TArticleStats; interactionState: TArticleInteractionState; path: TArticlePath } => {
  const stats = normalizeArticleStats(result.articleStats)
  const currentPath = { community: stats.community, thread: stats.thread, innerId: stats.innerId }
  if (articlePathKey(currentPath) !== articlePathKey(path)) {
    const oldKey = articlePathKey(path)
    const oldStats = articleStatsCache.queries(queryClient, path)
    const oldViewer = accountScope
      ? articleInteractionStateQueries(queryClient, accountScope, path)
      : []
    // Cancellation restores pre-fetch state synchronously; retain newer patches for unrelated batch entries.
    for (const query of oldStats) {
      const { dataUpdatedAt } = query.state
      const previous = query.state.data as TArticleStats | TArticleStats[] | undefined
      void queryClient.cancelQueries({ queryKey: query.queryKey, exact: true })
      const data = Array.isArray(previous)
        ? previous.filter((entry) => !sameArticle(entry, path))
        : undefined
      if (data === undefined) {
        query.setState({ data, status: 'pending', dataUpdatedAt: 0, error: null })
      } else {
        query.setState({ data, status: 'success', dataUpdatedAt, error: null })
      }
    }

    for (const query of oldViewer) {
      const { dataUpdatedAt } = query.state
      const previous = query.state.data as Record<string, TArticleInteractionState> | undefined
      void queryClient.cancelQueries({ queryKey: query.queryKey, exact: true })
      if (previous) {
        const data = { ...previous }
        delete data[oldKey]
        query.setState({ data, status: 'success', dataUpdatedAt, error: null })
      } else if (query.state.data !== undefined) {
        query.setState({ data: undefined, status: 'pending', dataUpdatedAt: 0, error: null })
      }
    }
    if (accountScope) {
      clearArticleUpvoteReceipt(accountScope, oldKey)
      const requestsKey = memberPreviewRequests(accountScope, path).queryKey
      if (queryClient.getQueryData(requestsKey)) queryClient.setQueryData(requestsKey, [])
    }
    void invalidateExact(queryClient, [...oldStats, ...oldViewer])

    if (path.thread === THREAD.POST && path.community !== currentPath.community) {
      for (const query of queryClient.getQueryCache().findAll({
        predicate: ({ queryKey }) => isTicketFeedbackQuery(queryKey, path.community),
      })) {
        void markStale(queryClient, query.queryKey)
      }
    }
  }

  const interactionState = {
    ...result.interactionState,
    articleKey: articlePathKey(currentPath),
    observedAt: nextArticleInteractionObservation(),
    innerId: String(result.interactionState.innerId),
  } as TArticleInteractionState

  articleStatsCache.apply(queryClient, stats)
  if (accountScope) cacheArticleInteractionState(queryClient, accountScope, interactionState)

  return { stats, interactionState, path: currentPath }
}
