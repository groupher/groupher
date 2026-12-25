import type { TArticleStats, TArticleViewerState } from '~/spec'

/** Uses the count and membership captured from one published Bitmap revision. */
export const displayArticleUpvotes = (
  stats: TArticleStats | null | undefined,
  viewer: TArticleViewerState | undefined,
  active = viewer?.viewerHasUpvoted,
): number => {
  if (
    typeof active !== 'boolean' ||
    typeof viewer?.publishedUpvotesCount !== 'number' ||
    typeof viewer.publishedViewerHasUpvoted !== 'boolean'
  )
    return stats?.upvotesCount ?? 0
  return Math.max(
    0,
    viewer.publishedUpvotesCount + Number(active) - Number(viewer.publishedViewerHasUpvoted),
  )
}
