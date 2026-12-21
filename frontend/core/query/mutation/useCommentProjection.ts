'use client'

import { useQueryClient } from '@tanstack/react-query'
import { useCallback, useSyncExternalStore } from 'react'

import useMemberPreviews from '~/hooks/useMemberPreviews'
import { mergeCommentViewerState } from '~/lib/commentViewerState'
import { overlayCommentPreviews, type TMemberPreview } from '~/query/memberPreview'
import type { TComment } from '~/spec'

import { selectCommentFromCache, type TCommentTarget } from './comment'
import { readLatestCommentViewerState, readCommentReactionReceipt } from './commentReactionReceipt'

/** Subscribes to the canonical Comment projection without re-rendering for unrelated cache events. */
export default function useCommentProjection(
  target: TCommentTarget,
  accountScope: string,
  type: TMemberPreview['type'],
): TComment {
  const { comment, scope } = target
  const queryClient = useQueryClient()
  const previews = useMemberPreviews(
    accountScope,
    [target.articlePath],
    target.commentInnerId,
    type,
  )
  const subscribe = useCallback(
    (notify: () => void) => queryClient.getQueryCache().subscribe(notify),
    [queryClient],
  )
  const getSnapshot = useCallback(
    () => selectCommentFromCache(queryClient, scope, comment),
    [comment, queryClient, scope],
  )

  const current = useSyncExternalStore(subscribe, getSnapshot, () => comment)
  const getViewerSnapshot = useCallback(
    () =>
      readLatestCommentViewerState(
        queryClient,
        accountScope,
        target.articleKey,
        target.commentInnerId,
      ),
    [queryClient, accountScope, target.articleKey, target.commentInnerId],
  )
  const state = useSyncExternalStore(subscribe, getViewerSnapshot, () => undefined)
  const receipt = readCommentReactionReceipt(accountScope, target.articleKey, target.commentInnerId)
  const effective =
    receipt && (state?.observedAt || 0) < receipt.confirmedAt ? receipt.viewerState : state
  const displayed = effective
    ? mergeCommentViewerState(current, { [target.commentInnerId]: effective })
    : current
  return overlayCommentPreviews(displayed, previews.get(target.articleKey) || [])
}
