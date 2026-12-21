'use client'

import type { TArticle, TArticleStats, TArticleViewerState } from '~/spec'
import useAccount from '~/stores/account/hooks'

import { articlePathKey, articlePathOf } from '../articlePath'
import { articleUpvoteOperation } from './article'
import {
  overlayArticleUpvoteReceiptOnViewerState,
  readArticleUpvoteReceipt,
} from './articleReceipt'
import useOptimisticToggle from './optimistic/useOptimisticToggle'
import { displayArticleUpvotes } from './upvoteDisplay'

/** Returns the canonical Article reaction view model and a single toggle action. */
export default function useArticleUpvote(
  article: TArticle | null,
  stats?: TArticleStats | null,
  viewerState?: TArticleViewerState,
) {
  const account = useAccount()
  const { isPending, visibleState, error, toggle } = useOptimisticToggle(
    articleUpvoteOperation,
    article,
  )

  const accountScope = account.accountScope
  const entityKey = article ? articlePathKey(articlePathOf(article)) : ''
  const receipt = readArticleUpvoteReceipt(accountScope, entityKey)
  const currentViewer = overlayArticleUpvoteReceiptOnViewerState(
    viewerState ?? { articleKey: entityKey },
    receipt,
  )
  const active =
    (isPending ? visibleState : undefined) ??
    currentViewer.viewerHasUpvoted ??
    visibleState ??
    false
  return {
    count: displayArticleUpvotes(stats, currentViewer, active),
    isUpvoted: active,
    error,
    toggle,
  }
}
