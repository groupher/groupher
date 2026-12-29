import type { TWidgetItemEdit } from '@groupher/contracts/content-publish'
import { CONTENT_PUBLISH_ACTION } from '@groupher/contracts/content-publish'
import type { QueryKey } from '@tanstack/react-query'

import { browserGraphQLRequest } from '~/graphql/client'
import { stripCommentViewerState } from '~/lib/commentViewerState'
import { plateSourceFromJson, publishContentCommand } from '~/lib/contentPublisher'
import { invalidateMatching, invalidatePrefix } from '~/query/invalidation'
import { viewerQueryKeys } from '~/query/key'
import type { TComment } from '~/spec'
import commentsSchema from '~/unit/Comments/schema'

import { articleStatsCache, normalizeArticleStats } from '../../articleStats'
import type { TArticleStatsResponse } from '../../articleStatsNormalize'
import {
  cmdIntentError,
  cmdIntentRepository,
  createCmdIntent,
  failCmdIntent,
  markCmdIntentSending,
  removeCmdIntent,
} from '../cmdIntent'
import { writeCommentFeedReceipt } from '../commentReceipt'
import type {
  TAuthorityTarget,
  TOptimisticPlan,
  TOperationContext,
  TQueryTarget,
} from '../optimistic/types'
import {
  commentOperationQueueKey,
  commentQueryTargets,
  deleteCommentChanges,
  isCommentQueryForArticle,
  insertPendingCommentChanges,
  insertPendingReplyChanges,
  makePendingComment,
  patchCommentChanges,
  patchCommentEverywhere,
  reconcileCreatedComment,
  type TCommentLifecycleTarget,
  type TCommentTarget,
} from './cache'

type TCreatedCommentResult = {
  commandId: string
  comment: TComment
  articleStats: TArticleStatsResponse
}

const lifecycleQueryKeys = (
  context: TOperationContext,
  target: TCommentLifecycleTarget,
): readonly QueryKey[] => [
  ...commentQueryTargets(context.queryClient, target.scope).map(({ queryKey }) => queryKey),
  ...articleStatsCache
    .queries(context.queryClient, target.articlePath)
    .map(({ queryKey }) => queryKey),
]

const lifecycleCancelTargets = (
  context: TOperationContext,
  target: TCommentLifecycleTarget,
): readonly TQueryTarget[] =>
  lifecycleQueryKeys(context, target).map((queryKey) => ({ queryKey, exact: true }))

const lifecycleAuthorityTargets = (
  context: TOperationContext,
  target: TCommentLifecycleTarget,
): readonly TAuthorityTarget[] =>
  lifecycleQueryKeys(context, target).map((queryKey) => ({ queryKey }))

const makeCommentCreatePlan = (
  context: TOperationContext,
  target: TCommentLifecycleTarget,
  body: string,
  reply: boolean,
): TOptimisticPlan => {
  const pending = makePendingComment(context, target, body)
  const changes = reply
    ? insertPendingReplyChanges(context.queryClient, { ...target, pending }, context)
    : insertPendingCommentChanges(context.queryClient, { ...target, pending }, context)
  return { changes }
}

/**
 * Persists the comment intent before the optimistic row is committed, so the
 * local ledger is the first durable record of the submission. A missing ledger
 * throws instead of sending: a lost response would otherwise be unrecoverable.
 */
const createCommentIntent = async (
  context: TOperationContext,
  target: TCommentLifecycleTarget,
  operation: string,
  body: string,
): Promise<void> => {
  if (!context.accountScope) return
  const intent = await createCmdIntent({
    accountScope: context.accountScope,
    operation,
    targetKey: target.articleKey,
    target,
    input: body,
    commandId: context.commandId,
  })
  if (!intent) {
    throw cmdIntentError('storage_unavailable', {
      operation,
      commandId: context.commandId,
    })
  }
}

/**
 * Opens a `sending` lease on the shared commandId right before transport and
 * returns its `attemptId`, so a late failure only parks its own attempt.
 */
const claimCommentIntent = async (context: TOperationContext): Promise<string | null> => {
  if (!context.accountScope) return null
  const leased = await markCmdIntentSending(context.commandId, context.accountScope, {
    signal: context.signal,
  })
  if (!leased) {
    const current = await cmdIntentRepository.get(context.commandId)
    // A sibling tab still holds the lease: keep the command recoverable instead
    // of parking it as expired.
    if (current?.status === 'sending') {
      throw cmdIntentError('command_resolution_pending', { commandId: context.commandId })
    }
    throw cmdIntentError('command_result_expired', { commandId: context.commandId })
  }
  return leased.attemptId
}

/** Parks a failed comment intent as `unknown` (retryable) or `rejected` (terminal). */
const failCommentIntent = async (
  context: TOperationContext,
  attemptId: string | null,
  error: unknown,
): Promise<void> => {
  if (!context.accountScope) return
  await failCmdIntent(context.commandId, context.accountScope, attemptId, error)
}

const reconcileCreated = (
  context: TOperationContext,
  target: TCommentLifecycleTarget,
  _body: string,
  result: TCreatedCommentResult,
): void => {
  const articleStats = normalizeArticleStats(result.articleStats)
  articleStatsCache.apply(context.queryClient, articleStats)
  const confirmed = {
    ...result.comment,
    rootInnerId: target.parent?.rootInnerId || target.parentId || result.comment.innerId,
  }
  void invalidateMatching(context.queryClient, (query) =>
    isCommentQueryForArticle(query, target.scope),
  )
  reconcileCreatedComment(
    context.queryClient,
    target.scope,
    `pending:${context.commandId}`,
    stripCommentViewerState(confirmed),
  )
  if (!context.accountScope) return
  writeCommentFeedReceipt({
    type: 'create',
    commandId: result.commandId,
    accountScope: context.accountScope,
    articleKey: target.articleKey,
    comment: stripCommentViewerState(confirmed),
    commentRef: String(result.comment.innerId),
    parentId: target.parentId,
    publicProjection: {
      commentsRevision: articleStats.commentsRevision,
    },
  })
  void removeCmdIntent(context.commandId)
}

export const createCommentOperation = {
  name: 'comment.create',
  entityKey: (target: TCommentLifecycleTarget) => target.articleKey,
  queueKey: (target: TCommentLifecycleTarget) => commentOperationQueueKey(target),
  queriesToCancel: lifecycleCancelTargets,
  authorityTargets: lifecycleAuthorityTargets,
  prepare: async (
    context: TOperationContext,
    target: TCommentLifecycleTarget,
    body: string,
  ): Promise<TOptimisticPlan> => {
    await createCommentIntent(context, target, 'comment.create', body)
    return makeCommentCreatePlan(context, target, body, false)
  },
  execute: async (
    context: TOperationContext,
    target: TCommentLifecycleTarget,
    body: string,
  ): Promise<TCreatedCommentResult> => {
    const attemptId = await claimCommentIntent(context)
    try {
      const result = await publishContentCommand<TCreatedCommentResult>(
        {
          action: CONTENT_PUBLISH_ACTION.CREATE_COMMENT,
          target: { article: target.articlePath },
          payload: { content: plateSourceFromJson(body) },
          commandId: context.commandId,
        },
        { signal: context.signal, accountScope: context.accountScope },
      )
      return result
    } catch (error) {
      await failCommentIntent(context, attemptId, error)
      throw error
    }
  },
  reconcile: reconcileCreated,
}

export const replyCommentOperation = {
  name: 'comment.reply',
  entityKey: (target: TCommentLifecycleTarget) => `${target.articleKey}:${target.parentId}`,
  queueKey: (target: TCommentLifecycleTarget) => commentOperationQueueKey(target),
  queriesToCancel: lifecycleCancelTargets,
  authorityTargets: lifecycleAuthorityTargets,
  prepare: async (
    context: TOperationContext,
    target: TCommentLifecycleTarget,
    body: string,
  ): Promise<TOptimisticPlan> => {
    await createCommentIntent(context, target, 'comment.reply', body)
    return makeCommentCreatePlan(context, target, body, true)
  },
  execute: async (
    context: TOperationContext,
    target: TCommentLifecycleTarget,
    body: string,
  ): Promise<TCreatedCommentResult> => {
    if (!target.parentId) throw new Error('Reply parent is missing')
    const attemptId = await claimCommentIntent(context)
    try {
      const result = await publishContentCommand<TCreatedCommentResult>(
        {
          action: CONTENT_PUBLISH_ACTION.CREATE_COMMENT,
          target: { article: target.articlePath, parentId: target.parentId },
          payload: { content: plateSourceFromJson(body) },
          commandId: context.commandId,
        },
        { signal: context.signal, accountScope: context.accountScope },
      )
      return result
    } catch (error) {
      await failCommentIntent(context, attemptId, error)
      throw error
    }
  },
  reconcile: reconcileCreated,
}

type TUpdatedCommentResult = {
  commandId: string
  comment: TComment
  articleStats: TArticleStatsResponse
}

/** Updates a comment body through the same Action lifecycle as create/delete. */
type TCommentUpdate =
  | string
  | {
      body: string
      annotationNotes: Array<{ id: string; note: string }>
      itemEdits?: TWidgetItemEdit[]
    }
export const updateCommentOperation = {
  name: 'comment.update',
  entityKey: (target: TCommentTarget) => `${target.articleKey}:${target.commentInnerId}`,
  queueKey: (target: TCommentTarget) => commentOperationQueueKey(target),
  queriesToCancel: lifecycleCancelTargets,
  authorityTargets: lifecycleAuthorityTargets,
  prepare: (
    context: TOperationContext,
    target: TCommentTarget,
    input: TCommentUpdate,
  ): TOptimisticPlan => {
    const changes = patchCommentChanges(
      context.queryClient,
      target,
      'body',
      (comment) => ({
        ...comment,
        body: { ...(comment.body || {}), json: typeof input === 'string' ? input : input.body },
      }),
      context,
    )
    return { changes }
  },
  execute: async (
    _context: TOperationContext,
    target: TCommentTarget,
    input: TCommentUpdate,
  ): Promise<TUpdatedCommentResult> => {
    const result = await publishContentCommand<TUpdatedCommentResult>({
      action: CONTENT_PUBLISH_ACTION.UPDATE_COMMENT,
      target: { comment: target.commentPath },
      payload: {
        content: plateSourceFromJson(typeof input === 'string' ? input : input.body),
        ...(typeof input !== 'string' && {
          annotationNotes: input.annotationNotes,
          itemEdits: input.itemEdits,
        }),
      },
      expectedVersion: target.comment.bodyVersion ?? 0,
      commandId: _context.commandId,
    })
    return result
  },
  reconcile: (
    context: TOperationContext,
    target: TCommentTarget,
    _input: TCommentUpdate,
    result: TUpdatedCommentResult,
  ): void => {
    const articleStats = normalizeArticleStats(result.articleStats)
    articleStatsCache.apply(context.queryClient, articleStats)
    void invalidateMatching(context.queryClient, (query) =>
      isCommentQueryForArticle(query, target.scope),
    )
    patchCommentEverywhere(context.queryClient, target.scope, target.commentInnerId, (comment) => ({
      ...comment,
      ...stripCommentViewerState(result.comment),
      replies: comment.replies,
      rootInnerId: comment.rootInnerId,
    }))
    if (typeof _input !== 'string') {
      void invalidatePrefix(
        context.queryClient,
        viewerQueryKeys.pageAnnotations(
          context.accountScope ?? 'anonymous',
          target.scope.community,
          String(target.scope.articleInnerId),
        ),
      )
    }
    if (!context.accountScope) return
    writeCommentFeedReceipt({
      type: 'update',
      commandId: result.commandId,
      accountScope: context.accountScope,
      articleKey: target.articleKey,
      commentRef: target.commentInnerId,
      comment: stripCommentViewerState(result.comment),
      publicProjection: {
        commentsRevision: articleStats.commentsRevision,
      },
    })
  },
}

export const deleteCommentOperation = {
  name: 'comment.delete',
  entityKey: (target: TCommentTarget) => `${target.articleKey}:${target.commentInnerId}`,
  queueKey: (target: TCommentTarget) => commentOperationQueueKey(target),
  queriesToCancel: lifecycleCancelTargets,
  authorityTargets: lifecycleAuthorityTargets,
  prepare: (context: TOperationContext, target: TCommentTarget): TOptimisticPlan => {
    const changes = deleteCommentChanges(context.queryClient, target, context)
    return { changes }
  },
  execute: async (
    _context: TOperationContext,
    target: TCommentTarget,
  ): Promise<TUpdatedCommentResult> => {
    const result = await browserGraphQLRequest(commentsSchema.deleteComment, {
      comment: target.commentPath,
      commandId: _context.commandId,
    })
    if (!result.deleteComment) throw new Error('Delete comment response is empty')
    return result.deleteComment as unknown as TUpdatedCommentResult
  },
  reconcile: (
    context: TOperationContext,
    target: TCommentTarget,
    _input: undefined,
    result: TUpdatedCommentResult,
  ): void => {
    const articleStats = normalizeArticleStats(result.articleStats)
    articleStatsCache.apply(context.queryClient, articleStats)
    void invalidateMatching(context.queryClient, (query) =>
      isCommentQueryForArticle(query, target.scope),
    )
    void invalidatePrefix(
      context.queryClient,
      viewerQueryKeys.pageAnnotations(
        context.accountScope ?? 'anonymous',
        target.scope.community,
        String(target.scope.articleInnerId),
      ),
    )
    patchCommentEverywhere(context.queryClient, target.scope, target.commentInnerId, () => null)
    if (!context.accountScope) return
    writeCommentFeedReceipt({
      type: 'delete',
      commandId: result.commandId,
      accountScope: context.accountScope,
      articleKey: target.articleKey,
      commentRef: target.commentInnerId,
      publicProjection: {
        commentsRevision: articleStats.commentsRevision,
      },
    })
  },
}
