import type { TComment } from '~/spec'

type TRevisioned = {
  commentInteractionRevision?: number | null
  upvoteRevision?: number | null
  emotionStatsRevision?: number | null
  repliesRevision?: number | null
}

const isRecord = (value: unknown): value is Record<string, unknown> =>
  !!value && typeof value === 'object'

const isComment = (value: unknown): value is TComment & TRevisioned => {
  if (!isRecord(value)) return false
  return 'innerId' in value && !('community' in value) && ('body' in value || 'bodyHtml' in value)
}

const copyIfOlder = <T extends TRevisioned>(
  previous: T,
  next: T,
  revision: keyof TRevisioned,
  fields: readonly (keyof T)[],
): T => {
  const previousRevision = previous[revision]
  const nextRevision = next[revision]
  if (
    typeof previousRevision !== 'number' ||
    (typeof nextRevision === 'number' && nextRevision >= previousRevision)
  )
    return next

  const preserved = { ...next, [revision]: previousRevision } as T
  for (const field of fields) {
    if (field in previous) preserved[field] = previous[field]
  }
  return preserved
}

const sameComment = (left: TComment, right: TComment): boolean =>
  String(left.innerId) === String(right.innerId)

const mergeComment = (previous: TComment & TRevisioned, next: TComment & TRevisioned) => {
  if (!sameComment(previous, next)) return next
  const hasIndependent =
    typeof next.upvoteRevision === 'number' && typeof next.emotionStatsRevision === 'number'
  let interaction = hasIndependent
    ? copyIfOlder(
        previous,
        copyIfOlder(previous, next, 'upvoteRevision', ['upvotesCount']),
        'emotionStatsRevision',
        ['emotions'],
      )
    : copyIfOlder(previous, next, 'commentInteractionRevision', ['upvotesCount', 'emotions'])
  if (hasIndependent && (previous.upvoteRevision ?? -1) > (next.upvoteRevision ?? -1)) {
    interaction = {
      ...interaction,
      meta: { ...interaction.meta, isArticleAuthorUpvoted: previous.meta?.isArticleAuthorUpvoted },
    }
  }
  const replyFields = [
    'repliesCount',
    'hasReplyEntries',
    'replyParticipants',
    'lastReplyAt',
  ] as const
  const memberRefs = (comment: TComment) => comment.replyParticipants?.map((user) => user.ref)
  const conflict =
    typeof previous.repliesRevision === 'number' &&
    previous.repliesRevision === interaction.repliesRevision &&
    (previous.repliesCount !== interaction.repliesCount ||
      previous.hasReplyEntries !== interaction.hasReplyEntries ||
      previous.lastReplyAt !== interaction.lastReplyAt ||
      JSON.stringify(memberRefs(previous)) !== JSON.stringify(memberRefs(interaction)))
  let merged = copyIfOlder(previous, interaction, 'repliesRevision', replyFields)
  if (conflict) {
    console.warn('[Comment] equal repliesRevision has conflicting summary', next.innerId)
    merged = {
      ...merged,
      repliesCount: previous.repliesCount,
      hasReplyEntries: previous.hasReplyEntries,
      replyParticipants: previous.replyParticipants,
      lastReplyAt: previous.lastReplyAt,
    }
  }
  return {
    ...merged,
    replies: mergeCommentEntries(previous.replies, merged.replies),
    replyToComment:
      previous.replyToComment && merged.replyToComment
        ? mergeComment(previous.replyToComment, merged.replyToComment)
        : merged.replyToComment,
  }
}

const mergeCommentEntries = (previous: unknown, next: unknown): unknown => {
  if (!Array.isArray(previous) || !Array.isArray(next)) return next
  const previousByKey = new Map(
    previous.filter(isComment).map((comment) => [String(comment.innerId), comment]),
  )
  return next.map((comment) => {
    if (!isComment(comment)) return comment
    const previousComment = previousByKey.get(String(comment.innerId))
    return previousComment ? mergeComment(previousComment, comment) : comment
  })
}

/** Keeps newer Comment reaction projections when a background response is stale. */
export const preserveCommentProjection = (previous: unknown, next: unknown): unknown => {
  if (
    isRecord(previous) &&
    isRecord(next) &&
    Array.isArray(previous.pages) &&
    Array.isArray(next.pages)
  ) {
    const previousPages = previous.pages
    return {
      ...next,
      pages: next.pages.map((page, index) => preserveCommentProjection(previousPages[index], page)),
    }
  }
  if (isComment(previous) && isComment(next)) return mergeComment(previous, next)
  if (isRecord(previous) && isRecord(next) && 'entries' in previous && 'entries' in next) {
    return {
      ...next,
      entries: mergeCommentEntries(previous.entries, next.entries),
      ...(next.pinnedEntries
        ? { pinnedEntries: mergeCommentEntries(previous.pinnedEntries, next.pinnedEntries) }
        : {}),
    }
  }
  return next
}
