/**
 * Defines the retry-safe optimistic operation for setting Article upvote state.
 *
 *   UI set-state intent
 *     -> optimistic private viewer
 *     -> commandId GraphQL mutation
 *     -> committed stats/private reconciliation + confirmed receipt
 *
 * Public count snapshots remain authoritative. The display derives the viewer-adjusted count from
 * the paired published count and membership.
 */
import type { QueryClient } from '@tanstack/react-query'

import { THREAD } from '~/const/thread'
import { browserGraphQLRequest } from '~/graphql/client'
import type { ReactionOutcome } from '~/graphql/generated/graphql'
import type { TArticle } from '~/spec'

import { articlePathKey, articlePathOf, type TArticlePath } from '../../articlePath'
import { viewerQueryKeys } from '../../key'
import { requestMemberPreview } from '../../memberPreview'
import { articleInteractionStateQueries, type TArticleInteractionState } from '../../viewer'
import {
  isArticleUpvoteReceiptNewer,
  readArticleUpvoteReceipt,
  writeArticleUpvoteReceipt,
} from '../articleReceipt'
import { commitOptimisticCache, prepareOptimisticCache } from '../optimistic/errors'
import type {
  TOptimisticChange,
  TOptimisticPlan,
  TOptimisticToggleOperation,
  TOperationContext,
  TReadOperationContext,
  TQueryTarget,
} from '../optimistic/types'
import { applyArticleInteractionResult, type TArticleInteractionResult } from './result'
import {
  undoUpvoteBlog,
  undoUpvoteChangelog,
  undoUpvoteDoc,
  undoUpvotePost,
  upvoteBlog,
  upvoteChangelog,
  upvoteDoc,
  upvotePost,
} from './schema'
import { articleInteractionAuthorityTargets } from './targets'

type TArticleReactionResult = TArticleInteractionResult & {
  reactionOutcome: ReactionOutcome
}

const patchViewerChanges = (
  queryClient: QueryClient,
  accountScope: string,
  articleKey: string,
  nextViewerState: boolean,
  context: TOperationContext,
): TOptimisticChange[] => {
  return prepareOptimisticCache(() => {
    const changes: TOptimisticChange[] = []
    const prefix = viewerQueryKeys.articleInteractionStatePrefix(accountScope)
    for (const { queryKey } of queryClient.getQueryCache().findAll({ queryKey: prefix })) {
      const previous = queryClient.getQueryData<Record<string, TArticleInteractionState>>(queryKey)
      const before = previous?.[articleKey]?.viewerHasUpvoted
      const beforeObservation = previous?.[articleKey]?.observedAt
      if (!previous || typeof before !== 'boolean') continue
      const next = {
        ...previous,
        [articleKey]: { ...previous[articleKey], articleKey, viewerHasUpvoted: nextViewerState },
      }
      changes.push({
        type: 'field',
        queryKey,
        entityKey: articleKey,
        field: 'viewerHasUpvoted',
        before,
        optimistic: nextViewerState,
        commandId: context.commandId,
        rollback: 'restore-if-owned-value-and-revision-match',
        commit: () => commitOptimisticCache(() => queryClient.setQueryData(queryKey, next)),
        restore: () => {
          queryClient.setQueryData<Record<string, TArticleInteractionState>>(queryKey, (current) =>
            current?.[articleKey]?.viewerHasUpvoted === nextViewerState &&
            current[articleKey].observedAt === beforeObservation
              ? {
                  ...current,
                  [articleKey]: { ...current[articleKey], viewerHasUpvoted: before },
                }
              : current,
          )
        },
      })
    }
    return changes
  })
}

const requestArticleReaction = async (
  path: TArticlePath,
  nextViewerState: boolean,
  commandId: string,
  accountScope: string | null,
): Promise<TArticleReactionResult> => {
  const variables = { article: path, commandId }
  const request = (document: unknown) =>
    browserGraphQLRequest<Record<string, TArticleReactionResult | null>, typeof variables>(
      document as never,
      variables,
      { accountScope: accountScope || undefined },
    )
  const result =
    path.thread === THREAD.BLOG
      ? nextViewerState
        ? (await request(upvoteBlog)).upvoteBlog
        : (await request(undoUpvoteBlog)).undoUpvoteBlog
      : path.thread === THREAD.CHANGELOG
        ? nextViewerState
          ? (await request(upvoteChangelog)).upvoteChangelog
          : (await request(undoUpvoteChangelog)).undoUpvoteChangelog
        : path.thread === THREAD.DOC
          ? nextViewerState
            ? (await request(upvoteDoc)).upvoteDoc
            : (await request(undoUpvoteDoc)).undoUpvoteDoc
          : nextViewerState
            ? (await request(upvotePost)).upvotePost
            : (await request(undoUpvotePost)).undoUpvotePost
  if (!result) throw new Error('Article upvote response is empty')
  return result as TArticleReactionResult
}

/** Serialized optimistic upvote operation with private rollback and committed reconciliation. */
export const articleUpvoteOperation = {
  name: 'article.upvote',
  recoverReaction: true,
  entityKey: (article: TArticle) => articlePathKey(articlePathOf(article)),
  queueKey: (article: TArticle) =>
    `article:${article.id ?? articlePathKey(articlePathOf(article))}:reaction`,
  read: (context: TReadOperationContext, article: TArticle): boolean => {
    const articleKey = articlePathKey(articlePathOf(article))
    const receipt = readArticleUpvoteReceipt(context.accountScope, articleKey)
    const viewer = context.accountScope
      ? context.queryClient
          .getQueryCache()
          .findAll({
            queryKey: viewerQueryKeys.articleInteractionStatePrefix(context.accountScope),
          })
          .map(
            ({ queryKey }) =>
              context.queryClient.getQueryData<Record<string, TArticleInteractionState>>(
                queryKey,
              )?.[articleKey],
          )
          .filter((state): state is TArticleInteractionState => Boolean(state))
          .sort((a, b) => b.observedAt - a.observedAt)[0]
      : undefined
    if (receipt && isArticleUpvoteReceiptNewer(viewer, receipt))
      return receipt.viewerState.viewerHasUpvoted
    if (viewer) return viewer.viewerHasUpvoted
    return false
  },
  queriesToCancel: (context: TOperationContext, article: TArticle): readonly TQueryTarget[] =>
    context.accountScope
      ? articleInteractionStateQueries(
          context.queryClient,
          context.accountScope,
          articlePathOf(article),
        ).map(({ queryKey }) => ({ queryKey, exact: true }))
      : [],
  authorityTargets: (context: TOperationContext, article: TArticle) =>
    articleInteractionAuthorityTargets(context, article),
  prepare: (
    context: TOperationContext,
    article: TArticle,
    nextViewerState: boolean,
  ): TOptimisticPlan => {
    const path = articlePathOf(article)
    const articleKey = articlePathKey(path)
    const changes: TOptimisticChange[] = []
    if (context.accountScope) {
      changes.push(
        ...patchViewerChanges(
          context.queryClient,
          context.accountScope,
          articleKey,
          nextViewerState,
          context,
        ),
      )
    }
    return { changes }
  },
  execute: (context: TOperationContext, article: TArticle, nextViewerState: boolean) =>
    requestArticleReaction(
      articlePathOf(article),
      nextViewerState,
      context.commandId,
      context.accountScope,
    ),
  reconcile: (
    context: TOperationContext,
    article: TArticle,
    nextViewerState: boolean,
    result: TArticleReactionResult,
  ) => {
    const path = articlePathOf(article)
    const { interactionState, path: currentPath } = applyArticleInteractionResult(
      context.queryClient,
      context.accountScope,
      path,
      result,
    )
    if (result.previewRequested)
      requestMemberPreview(context.queryClient, context.accountScope, currentPath, {
        type: 'UPVOTE',
        commandId: result.commandId,
      })
    const viewerHasUpvoted = interactionState.viewerHasUpvoted
    if (context.accountScope) {
      writeArticleUpvoteReceipt({
        accountScope: context.accountScope,
        entityKey: articlePathKey(currentPath),
        commandId: context.commandId,
        viewerHasUpvoted,
        interactionRevision: interactionState.interactionRevision,
        publishedUpvotesCount: interactionState.publishedUpvotesCount,
        publishedViewerHasUpvoted: interactionState.publishedViewerHasUpvoted,
        observedAt: interactionState.observedAt,
      })
    }
  },
} satisfies TOptimisticToggleOperation<TArticle, TArticleReactionResult>
