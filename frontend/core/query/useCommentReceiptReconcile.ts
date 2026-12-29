'use client'

import { useQuery, useQueryClient } from '@tanstack/react-query'
import { useEffect, useMemo } from 'react'

import { THREAD } from '~/const/thread'
import { CONFIRMED_COMMENT_RECEIPT_MAX_REFS } from '~/constant/cache'
import {
  commentViewerStateFromResult,
  stripCommentViewerState,
  type TCommentViewerStates,
} from '~/lib/commentViewerState'
import type { TArticle, TComment } from '~/spec'
import useAccount from '~/stores/account/hooks'

import { Q } from './client'
import { viewerQueryKeys } from './key'
import { patchCommentEverywhere, type TCommentScope } from './mutation/comment'
import {
  clearCommentReactionReceipt,
  readCommentReactionReceipts,
} from './mutation/commentReactionReceipt'
import { clearCommentFeedReceipt, readCommentFeedReceipts } from './mutation/commentReceipt'

const publicComment = (comment: TComment): TComment => stripCommentViewerState(comment)

const mergeViewerState = (
  queryClient: ReturnType<typeof useQueryClient>,
  accountScope: string,
  articleKey: string,
  comment: TComment,
  observedAt: number,
): void => {
  queryClient.setQueriesData<TCommentViewerStates>(
    { queryKey: viewerQueryKeys.commentStatePrefix(accountScope, articleKey) },
    (states) => {
      if (!states) return states
      const key = String(comment.innerId)
      const existing = states[key]
      if ((existing?.observedAt || 0) > observedAt) return states
      return { ...states, [key]: commentViewerStateFromResult(comment, observedAt) }
    },
  )
}

/** Reconciles confirmed Comment receipts through one bounded private batch read. */
export default function useCommentReceiptReconcile(article: TArticle | null | undefined) {
  const queryClient = useQueryClient()
  const account = useAccount()
  const accountScope = account.accountScope

  const scope = useMemo<TCommentScope | null>(() => {
    if (!article?.community?.slug || !article.meta?.thread || article.innerId === undefined)
      return null
    return {
      community: article.community.slug,
      thread: article.meta.thread,
      articleInnerId: String(article.innerId),
    }
  }, [article])
  const articleKey = scope
    ? `${scope.community}:${scope.thread}:${String(scope.articleInnerId)}`
    : ''
  const receipts = useMemo(() => {
    if (!accountScope || !scope)
      return { feedByRef: new Map(), reactionByRef: new Map(), refs: [] as string[] }
    const feedByRef = new Map(
      readCommentFeedReceipts(accountScope, articleKey).map((receipt) => [
        receipt.commentRef,
        receipt,
      ]),
    )
    const reactionByRef = new Map(
      readCommentReactionReceipts(accountScope, articleKey).map((receipt) => [
        receipt.commentRef,
        receipt,
      ]),
    )
    const confirmedAtByRef = new Map<string, number>()
    for (const receipt of feedByRef.values())
      confirmedAtByRef.set(
        receipt.commentRef,
        Math.max(confirmedAtByRef.get(receipt.commentRef) || 0, receipt.confirmedAt),
      )
    for (const receipt of reactionByRef.values())
      confirmedAtByRef.set(
        receipt.commentRef,
        Math.max(confirmedAtByRef.get(receipt.commentRef) || 0, receipt.confirmedAt),
      )
    const refs = [...confirmedAtByRef]
      .sort(
        ([leftRef, leftAt], [rightRef, rightAt]) =>
          rightAt - leftAt || leftRef.localeCompare(rightRef),
      )
      .slice(0, CONFIRMED_COMMENT_RECEIPT_MAX_REFS)
      .map(([commentRef]) => commentRef)
      .sort()
    return { feedByRef, reactionByRef, refs }
  }, [accountScope, articleKey, scope])

  const query = useQuery(
    Q.comment.reconcile(
      scope?.community || '',
      scope?.thread || THREAD.POST,
      scope?.articleInnerId || '',
      receipts.refs,
      accountScope || '',
    ),
  )

  useEffect(() => {
    if (!accountScope || !scope || !query.data) return
    const confirmedArticle = query.data.article
    for (const [commentRef, rawComment] of Object.entries(query.data.comments)) {
      const reactionReceipt = receipts.reactionByRef.get(commentRef)
      const feedReceipt = receipts.feedByRef.get(commentRef)
      const feedRevision = feedReceipt?.publicProjection.commentsRevision

      if (!rawComment) {
        if (reactionReceipt) clearCommentReactionReceipt(accountScope, articleKey, commentRef)
        if (
          feedReceipt?.type === 'delete' &&
          (typeof feedRevision !== 'number' || confirmedArticle.commentsRevision >= feedRevision)
        ) {
          clearCommentFeedReceipt(accountScope, articleKey, commentRef)
        }
        continue
      }

      const comment = rawComment as TComment
      if (reactionReceipt && query.data.observedAt > reactionReceipt.confirmedAt) {
        clearCommentReactionReceipt(accountScope, articleKey, commentRef)
      }

      if (feedReceipt?.type === 'delete') {
        // A private read that still returns a live Comment means the feed has
        // not converged yet; leave the tombstone active.
        const lifecycle = (comment as TComment & { lifecycle?: { state?: string } }).lifecycle
        if (lifecycle?.state === 'DELETED' || comment.body === undefined) {
          clearCommentFeedReceipt(accountScope, articleKey, commentRef)
        }
        continue
      }

      const publicValue = publicComment(comment)
      patchCommentEverywhere(queryClient, scope, commentRef, (current) => ({
        ...current,
        ...publicValue,
        ...(typeof current.commentInteractionRevision === 'number' &&
        typeof publicValue.commentInteractionRevision === 'number' &&
        current.commentInteractionRevision > publicValue.commentInteractionRevision
          ? {
              commentInteractionRevision: current.commentInteractionRevision,
              upvotesCount: current.upvotesCount,
              emotions: current.emotions,
            }
          : {}),
        replies: current.replies,
        rootInnerId: current.rootInnerId,
      }))
      mergeViewerState(queryClient, accountScope, articleKey, comment, query.data.observedAt)
      if (
        feedReceipt &&
        (typeof feedRevision !== 'number' || confirmedArticle.commentsRevision >= feedRevision)
      ) {
        clearCommentFeedReceipt(accountScope, articleKey, commentRef)
      }
    }
  }, [accountScope, articleKey, query.data, queryClient, receipts, scope])

  return query
}
