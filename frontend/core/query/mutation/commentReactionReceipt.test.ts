import { CONFIRMED_COMMENT_RECEIPT_MAX_REFS } from '~/constant/cache'
import type { TComment } from '~/spec'

import {
  overlayCommentReactionReceipt,
  readCommentReactionReceipt,
  readCommentReactionReceipts,
  writeCommentReactionReceipt,
} from './commentReactionReceipt'

const scope = { accountScope: 'acct-a', articleKey: 'home:POST:42', commentRef: 'comment-1' }
const privateState = {
  viewerHasUpvoted: true,
  emotionFlags: { HEART: true, BEER: true } as const,
  publishedUpvotesCount: 4,
  publishedViewerHasUpvoted: false,
  emotionPairs: { HEART: { count: 0, included: false }, BEER: { count: 2, included: true } },
  observedAt: 100,
}

describe('comment reaction receipts', () => {
  beforeEach(() => window.sessionStorage.clear())

  it('keeps the newer private observation and ignores a late result', () => {
    writeCommentReactionReceipt({ commandId: 'new', ...scope, viewerState: privateState })
    writeCommentReactionReceipt({
      commandId: 'old',
      ...scope,
      viewerState: { ...privateState, viewerHasUpvoted: false, observedAt: 99 },
    })
    const receipt = readCommentReactionReceipt(
      scope.accountScope,
      scope.articleKey,
      scope.commentRef,
    )
    expect(receipt).toMatchObject({ commandId: 'new', schemaVersion: 5, viewerState: privateState })
    expect(receipt).not.toHaveProperty('publicProjection')
  })

  it('renders complete pairs with multiple independent viewer emotions without changing the public input', () => {
    writeCommentReactionReceipt({ commandId: 'new', ...scope, viewerState: privateState })
    const comment: TComment = {
      innerId: scope.commentRef,
      upvotesCount: 9,
      commentInteractionRevision: 20,
      emotions: [{ type: 'BEER', count: 9 }],
    }
    const receipt = readCommentReactionReceipt(
      scope.accountScope,
      scope.articleKey,
      scope.commentRef,
    )!
    expect(overlayCommentReactionReceipt(comment, receipt)).toMatchObject({
      upvotesCount: 5,
      commentInteractionRevision: 20,
      viewerHasUpvoted: true,
      emotions: [
        { type: 'BEER', count: 2, viewerHasReacted: true },
        { type: 'HEART', count: 1, viewerHasReacted: true },
      ],
    })
    expect(comment.upvotesCount).toBe(9)
    expect(readCommentReactionReceipt('acct-b', scope.articleKey, scope.commentRef)).toBeNull()
  })

  it('bounds reaction receipts for one Article', () => {
    for (let index = 0; index <= CONFIRMED_COMMENT_RECEIPT_MAX_REFS; index += 1) {
      writeCommentReactionReceipt({
        commandId: `op-${index}`,
        ...scope,
        commentRef: `comment-${index}`,
        viewerState: privateState,
      })
    }
    expect(readCommentReactionReceipts(scope.accountScope, scope.articleKey)).toHaveLength(
      CONFIRMED_COMMENT_RECEIPT_MAX_REFS,
    )
  })
})
