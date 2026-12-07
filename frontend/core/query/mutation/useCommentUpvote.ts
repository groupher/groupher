'use client'

import type { TComment } from '~/spec'
import useAccount from '~/stores/account/hooks'

import { commentUpvoteOperation } from './comment'
import useOptimisticToggle from './optimistic/useOptimisticToggle'
import useCommentProjection from './useCommentProjection'
import useCommentTarget from './useCommentTarget'

/** Binds the shared optimistic toggle to one Comment upvote. */
export default function useCommentUpvote(comment: TComment) {
  const account = useAccount()
  const target = useCommentTarget(comment)
  const { visibleState, error, toggle } = useOptimisticToggle(commentUpvoteOperation, target)
  const visibleComment = useCommentProjection(target, account.accountScope || '', 'UPVOTE')

  return {
    count: visibleComment.upvotesCount || 0,
    latestUsers: visibleComment.meta?.latestUpvotedUsers,
    isUpvoted: Boolean(visibleState),
    error,
    toggle,
  }
}
