import { browserGraphQLRequest } from '~/graphql/client'
import { commentViewerStateFromResult, type TCommentViewerStates } from '~/lib/commentViewerState'
import type { TEmotionRawType, TEmotionType } from '~/spec'
import commentsSchema from '~/unit/Comments/schema'

import { viewerQueryKeys } from '../../key'
import { requestMemberPreview } from '../../memberPreview'
import { writeCommentReactionReceipt } from '../commentReactionReceipt'
import type { TOperationContext, TReadOperationContext } from '../optimistic/types'
import {
  commentOperationQueueKey,
  commentReactionAuthorityTargets,
  commentReactionCancelTargets,
  makeCommentReactionPlan,
  patchCommentEverywhere,
  patchCommentViewerState,
  publicEmotions,
  selectCommentFromCache,
  type TCommentMutationResult,
  type TCommentTarget,
} from './cache'

const mergePublishedReaction = (
  comment: TCommentTarget['comment'],
  result: TCommentMutationResult,
) => {
  const newerUpvote =
    typeof result.upvoteRevision === 'number'
      ? result.upvoteRevision >= (comment.upvoteRevision ?? -1)
      : (result.commentInteractionRevision ?? 0) >= (comment.commentInteractionRevision ?? 0)
  const newerEmotion =
    typeof result.emotionStatsRevision === 'number'
      ? result.emotionStatsRevision >= (comment.emotionStatsRevision ?? -1)
      : (result.commentInteractionRevision ?? 0) >= (comment.commentInteractionRevision ?? 0)
  return {
    ...comment,
    ...(newerUpvote
      ? {
          upvotesCount: result.upvotesCount,
          upvoteRevision: result.upvoteRevision,
          ...(result.meta ? { meta: result.meta } : {}),
        }
      : {}),
    ...(newerEmotion
      ? { emotions: publicEmotions(result), emotionStatsRevision: result.emotionStatsRevision }
      : {}),
    commentInteractionRevision: Math.max(
      comment.commentInteractionRevision ?? 0,
      result.commentInteractionRevision ?? 0,
    ),
  }
}

export const commentUpvoteOperation = {
  name: 'comment.upvote',
  recoverReaction: true,
  entityKey: (target: TCommentTarget) => `${target.articleKey}:${target.commentInnerId}`,
  queueKey: (target: TCommentTarget) => commentOperationQueueKey(target),
  read: (context: TReadOperationContext, target: TCommentTarget): boolean => {
    if (context.accountScope) {
      const prefix = viewerQueryKeys.commentStatePrefix(context.accountScope, target.articleKey)
      for (const { queryKey } of context.queryClient
        .getQueryCache()
        .findAll({ queryKey: prefix })) {
        const state =
          context.queryClient.getQueryData<TCommentViewerStates>(queryKey)?.[target.commentInnerId]
        if (typeof state?.viewerHasUpvoted === 'boolean') return state.viewerHasUpvoted
      }
    }
    return Boolean(
      target.comment.viewerHasUpvoted ??
      selectCommentFromCache(context.queryClient, target.scope, target.comment).viewerHasUpvoted,
    )
  },
  queriesToCancel: commentReactionCancelTargets,
  authorityTargets: commentReactionAuthorityTargets,
  prepare: (context: TOperationContext, target: TCommentTarget, next: boolean) =>
    makeCommentReactionPlan(context, target, 'viewerHasUpvoted', next),
  execute: async (
    _context: TOperationContext,
    target: TCommentTarget,
    next: boolean,
  ): Promise<TCommentMutationResult> => {
    const result = next
      ? (
          await browserGraphQLRequest(
            commentsSchema.upvoteComment,
            {
              comment: target.commentPath,
              commandId: _context.commandId,
            },
            { accountScope: _context.accountScope || undefined },
          )
        ).upvoteComment
      : (
          await browserGraphQLRequest(
            commentsSchema.undoUpvoteComment,
            {
              comment: target.commentPath,
              commandId: _context.commandId,
            },
            { accountScope: _context.accountScope || undefined },
          )
        ).undoUpvoteComment
    if (!result) throw new Error('Comment upvote response is empty')
    return result as unknown as TCommentMutationResult
  },
  reconcile: (
    context: TOperationContext,
    target: TCommentTarget,
    nextViewerState: boolean,
    result: TCommentMutationResult,
  ): void => {
    if (result.previewRequested)
      requestMemberPreview(context.queryClient, context.accountScope, target.articlePath, {
        type: 'UPVOTE',
        commandId: context.commandId,
        commentInnerId: target.commentInnerId,
      })
    patchCommentEverywhere(context.queryClient, target.scope, target.commentInnerId, (comment) =>
      mergePublishedReaction(comment, result),
    )
    if (context.accountScope) {
      patchCommentViewerState(
        context.queryClient,
        context.accountScope,
        target.articleKey,
        target.commentInnerId,
        (state) => ({
          ...state,
          ...commentViewerStateFromResult(result),
          viewerHasUpvoted:
            typeof result.viewerHasUpvoted === 'boolean'
              ? result.viewerHasUpvoted
              : nextViewerState,
        }),
      )
    }
    if (context.accountScope && result.reactionOutcome !== 'UNCHANGED') {
      writeCommentReactionReceipt({
        commandId: context.commandId,
        accountScope: context.accountScope,
        articleKey: target.articleKey,
        commentRef: target.commentInnerId,
        viewerState: {
          ...commentViewerStateFromResult(result),
          viewerHasUpvoted:
            typeof result.viewerHasUpvoted === 'boolean'
              ? result.viewerHasUpvoted
              : nextViewerState,
        },
      })
    }
  },
}

export type TCommentEmotionTarget = TCommentTarget & { emotionName: TEmotionType }

export const commentEmotionOperation = {
  name: 'comment.emotion',
  recoverReaction: true,
  entityKey: (target: TCommentEmotionTarget) =>
    `${target.articleKey}:${target.commentInnerId}:${target.emotionName}`,
  queueKey: (target: TCommentEmotionTarget) => commentOperationQueueKey(target),
  read: (context: TReadOperationContext, target: TCommentEmotionTarget): boolean => {
    if (context.accountScope) {
      const prefix = viewerQueryKeys.commentStatePrefix(context.accountScope, target.articleKey)
      for (const { queryKey } of context.queryClient
        .getQueryCache()
        .findAll({ queryKey: prefix })) {
        const state =
          context.queryClient.getQueryData<TCommentViewerStates>(queryKey)?.[target.commentInnerId]
        const value = state?.emotionFlags[target.emotionName as never]
        if (typeof value === 'boolean') return value
      }
    }
    const comment = selectCommentFromCache(context.queryClient, target.scope, target.comment)
    const emotion =
      (target.comment.emotions || []).find((item) => item.type === target.emotionName) ||
      (comment.emotions || []).find((item) => item.type === target.emotionName)
    return Boolean(emotion?.viewerHasReacted)
  },
  queriesToCancel: commentReactionCancelTargets,
  authorityTargets: commentReactionAuthorityTargets,
  prepare: (context: TOperationContext, target: TCommentEmotionTarget, next: boolean) =>
    makeCommentReactionPlan(context, target, 'emotionFlags', {
      name: target.emotionName,
      enabled: next,
    }),
  execute: async (
    _context: TOperationContext,
    target: TCommentEmotionTarget,
    next: boolean,
  ): Promise<TCommentMutationResult> => {
    const emotion = target.emotionName as Exclude<TEmotionRawType, 'UPVOTE'>
    const result = next
      ? (
          await browserGraphQLRequest(
            commentsSchema.emotionToComment,
            {
              comment: target.commentPath,
              emotion,
              commandId: _context.commandId,
            },
            { accountScope: _context.accountScope || undefined },
          )
        ).emotionToComment
      : (
          await browserGraphQLRequest(
            commentsSchema.undoEmotionToComment,
            {
              comment: target.commentPath,
              emotion,
              commandId: _context.commandId,
            },
            { accountScope: _context.accountScope || undefined },
          )
        ).undoEmotionToComment
    if (!result) throw new Error('Comment emotion response is empty')
    return result as unknown as TCommentMutationResult
  },
  reconcile: (
    context: TOperationContext,
    target: TCommentEmotionTarget,
    nextViewerState: boolean,
    result: TCommentMutationResult,
  ): void => {
    if (result.previewRequested)
      requestMemberPreview(context.queryClient, context.accountScope, target.articlePath, {
        type: 'EMOTION',
        emotion: target.emotionName,
        commandId: context.commandId,
        commentInnerId: target.commentInnerId,
      })
    patchCommentEverywhere(context.queryClient, target.scope, target.commentInnerId, (comment) =>
      mergePublishedReaction(comment, result),
    )
    if (context.accountScope) {
      const confirmed = (result.emotions || []).find(
        (emotion) => emotion.type === target.emotionName,
      )
      patchCommentViewerState(
        context.queryClient,
        context.accountScope,
        target.articleKey,
        target.commentInnerId,
        (state) => ({
          ...state,
          ...commentViewerStateFromResult(result),
          emotionFlags: {
            ...commentViewerStateFromResult(result).emotionFlags,
            [target.emotionName]:
              typeof confirmed?.viewerHasReacted === 'boolean'
                ? confirmed.viewerHasReacted
                : nextViewerState,
          },
        }),
      )
    }
    if (context.accountScope && result.reactionOutcome !== 'UNCHANGED') {
      writeCommentReactionReceipt({
        commandId: context.commandId,
        accountScope: context.accountScope,
        articleKey: target.articleKey,
        commentRef: target.commentInnerId,
        viewerState: {
          ...commentViewerStateFromResult(result),
          emotionFlags: {
            ...commentViewerStateFromResult(result).emotionFlags,
            [target.emotionName]: nextViewerState,
          },
        },
      })
    }
  },
}
