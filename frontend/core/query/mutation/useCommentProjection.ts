'use client'

import { useQueryClient } from '@tanstack/react-query'
import { useCallback, useSyncExternalStore } from 'react'

import useMemberPreviews from '~/hooks/useMemberPreviews'
import { overlayCommentPreviews, type TMemberPreview } from '~/query/memberPreview'
import type { TComment } from '~/spec'

import { selectCommentFromCache, type TCommentTarget } from './comment'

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
  return overlayCommentPreviews(current, previews.get(target.articleKey) || [])
}
