/**
 * Defines the retry-safe set-state operation for one Article emotion.
 *
 *   Article + emotion + desired state
 *     -> thread-specific commandId mutation
 *     -> committed ArticleStats / InteractionState payload
 *     -> owner-wise cache reconciliation
 *
 * The backend rejects reserved upvote/collect emotions; this module routes only supported emotion
 * values and does not optimistically invent aggregate emotion counts.
 */
import type { QueryClient } from '@tanstack/react-query'

import { THREAD } from '~/const/thread'
import { browserGraphQLRequest } from '~/graphql/client'
import type { ReactionOutcome } from '~/graphql/generated/graphql'
import type { TArticle, TEmotionType } from '~/spec'

import { articlePathKey, articlePathOf } from '../../articlePath'
import { articleStatsCache } from '../../articleStats'
import { requestMemberPreview } from '../../memberPreview'
import { articleInteractionStateQueries } from '../../viewer'
import { executeOptimisticOperation } from '../optimistic/execute'
import type { TOptimisticOperation, TOperationContext } from '../optimistic/types'
import { applyArticleInteractionResult, type TArticleInteractionResult } from './result'
import {
  emotionToBlog,
  emotionToChangelog,
  emotionToDoc,
  emotionToPost,
  undoEmotionToBlog,
  undoEmotionToChangelog,
  undoEmotionToDoc,
  undoEmotionToPost,
} from './schema'
import { articleInteractionAuthorityTargets } from './targets'

type TArticleEmotionTarget = { article: TArticle; emotion: TEmotionType }
type TArticleEmotionResult = TArticleInteractionResult & { reactionOutcome: ReactionOutcome }

const requestArticleEmotion = async (
  context: TOperationContext,
  target: TArticleEmotionTarget,
  next: boolean,
): Promise<TArticleEmotionResult> => {
  const path = articlePathOf(target.article)
  const variables = {
    article: path,
    emotion: target.emotion,
    commandId: context.commandId,
  }
  const request = (document: unknown) =>
    browserGraphQLRequest<Record<string, TArticleEmotionResult | null>, typeof variables>(
      document as never,
      variables,
      { accountScope: context.accountScope || undefined },
    )

  const result =
    path.thread === THREAD.BLOG
      ? next
        ? (await request(emotionToBlog)).emotionToBlog
        : (await request(undoEmotionToBlog)).undoEmotionToBlog
      : path.thread === THREAD.CHANGELOG
        ? next
          ? (await request(emotionToChangelog)).emotionToChangelog
          : (await request(undoEmotionToChangelog)).undoEmotionToChangelog
        : path.thread === THREAD.DOC
          ? next
            ? (await request(emotionToDoc)).emotionToDoc
            : (await request(undoEmotionToDoc)).undoEmotionToDoc
          : next
            ? (await request(emotionToPost)).emotionToPost
            : (await request(undoEmotionToPost)).undoEmotionToPost

  if (!result) throw new Error('Article emotion response is empty')
  return result
}

/** Thread-aware emotion operation used by the generic optimistic executor. */
export const articleEmotionOperation = {
  name: 'article.emotion',
  recoverReaction: true,
  entityKey: (target: TArticleEmotionTarget) =>
    `${articlePathKey(articlePathOf(target.article))}:${target.emotion}`,
  queueKey: (target: TArticleEmotionTarget) =>
    `article:${articlePathKey(articlePathOf(target.article))}:reaction`,
  queriesToCancel: (context, target) => [
    ...articleStatsCache
      .queries(context.queryClient, articlePathOf(target.article))
      .map(({ queryKey }) => ({ queryKey, exact: true as const })),
    ...(context.accountScope
      ? articleInteractionStateQueries(
          context.queryClient,
          context.accountScope,
          articlePathOf(target.article),
        ).map(({ queryKey }) => ({ queryKey, exact: true as const }))
      : []),
  ],
  authorityTargets: (context, target) =>
    articleInteractionAuthorityTargets(context, target.article),
  execute: requestArticleEmotion,
  reconcile: (context, target, _next, result) => {
    const { path: currentPath } = applyArticleInteractionResult(
      context.queryClient,
      context.accountScope,
      articlePathOf(target.article),
      result,
    )
    if (result.previewRequested)
      requestMemberPreview(context.queryClient, context.accountScope, currentPath, {
        type: 'EMOTION',
        emotion: target.emotion,
        commandId: result.commandId,
      })
  },
} satisfies TOptimisticOperation<TArticleEmotionTarget, boolean, TArticleEmotionResult>

/** Executes one emotion set-state intent and applies the committed public/private projections. */
export const setArticleEmotion = (
  queryClient: QueryClient,
  accountScope: string,
  article: TArticle,
  emotion: TEmotionType,
  next: boolean,
  commandId?: string,
): Promise<TArticleEmotionResult> =>
  executeOptimisticOperation({
    queryClient,
    accountScope,
    operation: articleEmotionOperation,
    target: { article, emotion },
    input: next,
    commandId,
  })
