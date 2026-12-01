import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { act, renderHook, waitFor } from '@testing-library/react'
import type { ReactNode } from 'react'

import type { TArticle } from '~/spec'

import type { TCmdIntent } from './mutation/cmdIntent'
import useCmdIntentRecovery from './useCmdIntentRecovery'

const mocks = vi.hoisted(() => ({
  recoverAccountIntents: vi.fn(),
  isCmdIntentRetryable: vi.fn(() => true),
  reinsertPendingComment: vi.fn(),
  retryCommentIntent: vi.fn(),
  discardCommentIntent: vi.fn(),
  subscribeCmdIntentChanges: vi.fn(() => () => {}),
  nextCmdIntentLeaseExpiry: vi.fn(async () => null),
}))

vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'user:test' }) }))
vi.mock('./mutation/cmdIntent', () => ({
  recoverAccountIntents: mocks.recoverAccountIntents,
  isCmdIntentRetryable: mocks.isCmdIntentRetryable,
  subscribeCmdIntentChanges: mocks.subscribeCmdIntentChanges,
  nextCmdIntentLeaseExpiry: mocks.nextCmdIntentLeaseExpiry,
}))
vi.mock('./mutation/cmdIntent/commentRecovery', () => ({
  COMMENT_INTENT_OPERATIONS: new Set(['comment.create', 'comment.reply']),
  reinsertPendingComment: mocks.reinsertPendingComment,
  retryCommentIntent: mocks.retryCommentIntent,
  discardCommentIntent: mocks.discardCommentIntent,
}))

const article = { community: { slug: 'c' }, thread: 'POST', innerId: '1' } as unknown as TArticle

const makeIntent = (commandId: string): TCmdIntent => ({
  commandId,
  accountScope: 'user:test',
  operation: 'comment.create',
  targetKey: 'c:POST:1',
  target: {
    scope: { community: 'c', thread: 'POST', articleInnerId: '1' },
    articlePath: {},
    articleKey: 'c:POST:1',
  },
  input: 'hello world',
  schemaVersion: 1,
  status: 'unknown',
  createdAt: Date.now() - 1000,
  firstAttemptAt: Date.now() - 1000,
  attemptId: null,
  attemptedAt: null,
  expiredAt: null,
  reason: 'transport_unknown',
})

describe('useCmdIntentRecovery', () => {
  beforeEach(() => {
    mocks.recoverAccountIntents.mockReset()
    mocks.recoverAccountIntents.mockResolvedValue([])
    mocks.reinsertPendingComment.mockReset()
    mocks.retryCommentIntent.mockReset()
    mocks.discardCommentIntent.mockReset()
    mocks.discardCommentIntent.mockResolvedValue(true)
  })

  it('drops a reconciled command from the recovery set so a later cache update cannot re-insert it (P1-5)', async () => {
    const commandId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
    mocks.recoverAccountIntents.mockResolvedValue([makeIntent(commandId)])

    const queryClient = new QueryClient({
      defaultOptions: { queries: { retry: false }, mutations: { retry: false } },
    })
    const wrapper = ({ children }: { children: ReactNode }) => (
      <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>
    )
    const { result } = renderHook(() => useCmdIntentRecovery(article), { wrapper })

    await waitFor(() => expect(result.current.pending).toHaveLength(1))
    expect(mocks.reinsertPendingComment).toHaveBeenCalledTimes(1)

    // Retry succeeded: the intent was reconciled and removed from IndexedDB, so
    // the recovery set must drop it (otherwise the next cache churn re-inserts
    // the pending row next to the confirmed comment).
    act(() => result.current.clearPending(commandId))
    expect(result.current.pending).toHaveLength(0)

    // A later query-cache update must not re-insert the removed command.
    mocks.reinsertPendingComment.mockClear()
    act(() => {
      queryClient.setQueryData(['comment', 'c', 'POST', '1'], { fresh: true })
    })
    expect(mocks.reinsertPendingComment).not.toHaveBeenCalled()
  })

  it('abandons a never-resent command and drops it from the recovery set', async () => {
    const commandId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
    mocks.recoverAccountIntents.mockResolvedValue([makeIntent(commandId)])

    const queryClient = new QueryClient({
      defaultOptions: { queries: { retry: false }, mutations: { retry: false } },
    })
    const wrapper = ({ children }: { children: ReactNode }) => (
      <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>
    )
    const { result } = renderHook(() => useCmdIntentRecovery(article), { wrapper })

    await waitFor(() => expect(result.current.pending).toHaveLength(1))

    let discarded = false
    await act(async () => {
      discarded = await result.current.discard(commandId)
    })

    expect(discarded).toBe(true)
    expect(mocks.discardCommentIntent).toHaveBeenCalledWith(queryClient, 'user:test', commandId)
    expect(result.current.pending).toHaveLength(0)
  })
})
