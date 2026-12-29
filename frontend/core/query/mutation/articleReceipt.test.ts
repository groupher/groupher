import { CONFIRMED_WRITE_RECEIPT_TTL_MS } from '~/constant/cache'

import {
  clearArticleUpvoteReceipt,
  overlayArticleUpvoteReceiptOnViewerState,
  readArticleUpvoteReceipt,
  writeArticleUpvoteReceipt,
} from './articleReceipt'
import { displayArticleUpvotes } from './upvoteDisplay'

const confirmation = {
  accountScope: 'acct-a',
  entityKey: 'home:POST:42',
  commandId: 'op-1',
  viewerHasUpvoted: true,
  interactionRevision: 20,
  publishedUpvotesCount: 100,
  publishedViewerHasUpvoted: false,
  observedAt: 10,
}

describe('Article upvote confirmation', () => {
  beforeEach(() => sessionStorage.clear())

  it('retains the latest private observation at the same public revision', () => {
    writeArticleUpvoteReceipt(confirmation)
    writeArticleUpvoteReceipt({
      ...confirmation,
      commandId: 'op-2',
      viewerHasUpvoted: false,
      observedAt: 11,
    })
    writeArticleUpvoteReceipt({ ...confirmation, commandId: 'late', observedAt: 9 })
    expect(readArticleUpvoteReceipt('acct-a', 'home:POST:42')).toMatchObject({
      schemaVersion: 6,
      commandId: 'op-2',
      interactionRevision: 20,
      observedAt: 11,
      viewerState: { viewerHasUpvoted: false },
    })
    expect(readArticleUpvoteReceipt('acct-b', 'home:POST:42')).toBeNull()
  })

  it('clears a session confirmation explicitly and retains its configured TTL', () => {
    writeArticleUpvoteReceipt(confirmation)
    const receipt = readArticleUpvoteReceipt('acct-a', 'home:POST:42')!
    expect(receipt.expiresAt - receipt.confirmedAt).toBe(CONFIRMED_WRITE_RECEIPT_TTL_MS)
    clearArticleUpvoteReceipt('acct-a', 'home:POST:42')
    expect(readArticleUpvoteReceipt('acct-a', 'home:POST:42')).toBeNull()
  })

  it('keeps the newer public pair and accepts a fresh private read across devices', () => {
    writeArticleUpvoteReceipt(confirmation)
    const receipt = readArticleUpvoteReceipt('acct-a', 'home:POST:42')
    const late = {
      articleKey: 'home:POST:42',
      observedAt: 9,
      interactionRevision: 21,
      publishedUpvotesCount: 103,
      publishedViewerHasUpvoted: false,
      viewerHasUpvoted: false,
    }
    expect(overlayArticleUpvoteReceiptOnViewerState(late, receipt)).toMatchObject({
      interactionRevision: 21,
      publishedUpvotesCount: 103,
      viewerHasUpvoted: true,
    })
    expect(
      overlayArticleUpvoteReceiptOnViewerState({ ...late, observedAt: 11 }, receipt)
        .viewerHasUpvoted,
    ).toBe(false)
  })

  it('calculates the six coherent public/private display combinations without altering public counts', () => {
    const pairs = [
      [100, false, false, 100],
      [100, false, true, 101],
      [103, false, true, 104],
      [104, true, true, 104],
      [104, true, false, 103],
      [103, false, false, 103],
    ] as const
    for (const [count, included, active, expected] of pairs) {
      expect(
        displayArticleUpvotes(null, {
          articleKey: 'home:POST:42',
          publishedUpvotesCount: count,
          publishedViewerHasUpvoted: included,
          viewerHasUpvoted: active,
        }),
      ).toBe(expected)
    }
  })
})
