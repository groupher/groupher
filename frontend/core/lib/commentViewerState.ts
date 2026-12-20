import type { TComment, TEmotionRawType } from '~/spec'

type TCommentEmotionType = Exclude<TEmotionRawType, 'UPVOTE'>

export type TCommentViewerState = {
  viewerHasUpvoted?: boolean
  observedAt?: number
  publishedUpvotesCount?: number
  publishedViewerHasUpvoted?: boolean
  emotionPairs?: Partial<Record<TCommentEmotionType, { count: number; included: boolean }>>
  emotionFlags: Partial<Record<TCommentEmotionType, boolean>>
}

export type TCommentViewerStates = Record<string, TCommentViewerState>

const stripComment = (comment: TComment): TComment => {
  const {
    viewerHasUpvoted: _viewerHasUpvoted,
    publishedViewerHasUpvoted: _published,
    ...publicComment
  } = comment
  const emotions = (comment.emotions || []).map((emotion) => {
    const {
      viewerHasReacted: _viewerHasReacted,
      publishedViewerHasReacted: _published,
      ...publicEmotion
    } = emotion
    return publicEmotion
  })

  return {
    ...publicComment,
    emotions: emotions.filter((emotion) => (emotion.count || 0) > 0),
    replies: comment.replies?.map(stripComment) || [],
    replyToComment: comment.replyToComment ? stripComment(comment.replyToComment) : null,
  } as TComment
}

/** Removes viewer-private fields from every comment-bearing path in one comment graph. */
export const stripCommentViewerState = (comment: TComment): TComment => stripComment(comment)

/** Gathers every comment innerId addressed by the viewer batch query. */
export const gatherCommentViewerIds = (comments: { entries: readonly TComment[] }): string[] => {
  const ids: string[] = []
  const visited = new Set<string>()

  const gather = (comment: TComment): void => {
    const innerId = String(comment.innerId)
    if (innerId.startsWith('pending:') || visited.has(innerId)) return
    visited.add(innerId)
    ids.push(innerId)

    for (const reply of comment.replies || []) gather(reply)
    if (comment.replyToComment) gather(comment.replyToComment)
  }

  for (const comment of comments.entries) gather(comment)
  return ids
}

let latestCommentObservation = 0

/** Orders private Comment observations independently of wall-clock ties. */
export const nextCommentObservation = (): number => {
  latestCommentObservation = Math.max(Date.now(), latestCommentObservation + 1)
  return latestCommentObservation
}

/** Builds one private confirmation from a complete Comment mutation or reconcile read. */
export const commentViewerStateFromResult = (
  comment: TComment,
  observedAt = nextCommentObservation(),
): TCommentViewerState => {
  const emotionFlags: TCommentViewerState['emotionFlags'] = {}
  const emotionPairs: NonNullable<TCommentViewerState['emotionPairs']> = {}
  for (const emotion of comment.emotions || []) {
    if (!emotion.type || emotion.type === 'UPVOTE') continue
    emotionFlags[emotion.type] = Boolean(emotion.viewerHasReacted)
    if (typeof emotion.count === 'number' && typeof emotion.publishedViewerHasReacted === 'boolean')
      emotionPairs[emotion.type] = {
        count: emotion.count,
        included: emotion.publishedViewerHasReacted,
      }
  }
  return {
    viewerHasUpvoted: comment.viewerHasUpvoted,
    publishedUpvotesCount: comment.upvotesCount,
    publishedViewerHasUpvoted: comment.publishedViewerHasUpvoted,
    emotionFlags,
    emotionPairs,
    observedAt,
  }
}

/** Displays the coherent published relation/count pair plus the current private Fact. */
export const mergeCommentViewerState = (
  comment: TComment,
  states: TCommentViewerStates,
): TComment => {
  const state = states[String(comment.innerId)]
  const emotions = (comment.emotions || []).map((emotion) => {
    const type = emotion.type as TCommentEmotionType
    const flag = state?.emotionFlags[type]
    const pair = state?.emotionPairs?.[type]
    if (typeof flag !== 'boolean') return emotion
    return {
      ...emotion,
      viewerHasReacted: flag,
      ...(pair ? { count: Math.max(0, pair.count + Number(flag) - Number(pair.included)) } : {}),
    }
  })
  for (const [type, flag] of Object.entries(state?.emotionFlags || {})) {
    if (!flag || emotions.some((emotion) => emotion.type === type)) continue
    const pair = state?.emotionPairs?.[type as TCommentEmotionType]
    emotions.push({
      type: type as TCommentEmotionType,
      viewerHasReacted: true,
      count: pair ? Math.max(0, pair.count + 1 - Number(pair.included)) : 0,
    })
  }
  const viewerHasUpvoted = state?.viewerHasUpvoted
  const paired =
    typeof state?.publishedUpvotesCount === 'number' &&
    typeof state.publishedViewerHasUpvoted === 'boolean' &&
    typeof viewerHasUpvoted === 'boolean'
  return {
    ...comment,
    ...(typeof viewerHasUpvoted === 'boolean' ? { viewerHasUpvoted } : {}),
    ...(paired
      ? {
          upvotesCount: Math.max(
            0,
            state.publishedUpvotesCount! +
              Number(viewerHasUpvoted) -
              Number(state.publishedViewerHasUpvoted),
          ),
        }
      : {}),
    emotions,
    replies: comment.replies?.map((reply) => mergeCommentViewerState(reply, states)) || [],
    replyToComment: comment.replyToComment
      ? mergeCommentViewerState(comment.replyToComment, states)
      : null,
  } as TComment
}
