import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { act, renderHook, waitFor } from '@testing-library/react'
import type { ReactNode } from 'react'

import useMemberPreviews from '~/hooks/useMemberPreviews'
import type { TArticle, TArticleStats } from '~/spec'

import { articlePathKey, type TArticlePath } from './articlePath'
import { overlayArticlePreviews, requestMemberPreview } from './memberPreview'

const fetchPreview = vi.hoisted(() => vi.fn())
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: fetchPreview }))

const path: TArticlePath = { community: 'home', thread: 'POST', innerId: '7' }
const cached: TArticle = {
  meta: {
    latestUpvotedUsers: [{ login: 'old' }],
    upvotePreviewRevision: 2,
    upvotePreviewPending: false,
  },
}
const resultOf = (login: string, revision: number, pending: boolean) => ({
  reactionMemberPreview: {
    latestUsers: [{ login }],
    previewRevision: revision,
    previewPending: pending,
  },
})

describe('confirmed member previews', () => {
  beforeEach(() => fetchPreview.mockReset())
  afterEach(() => vi.useRealTimers())

  async function advancePolling(ms: number) {
    await act(async () => {
      await vi.advanceTimersByTimeAsync(ms)
    })
  }

  function mount() {
    const client = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    })
    const wrapper = ({ children }: { children: ReactNode }) => (
      <QueryClientProvider client={client}>{children}</QueryClientProvider>
    )
    const hook = renderHook(
      () => {
        const previews = useMemberPreviews('actor', [path]).get(articlePathKey(path)) || []
        return overlayArticlePreviews(cached, previews).meta
      },
      { wrapper },
    )
    const confirm = (id: string) =>
      act(() => {
        requestMemberPreview(client, 'actor', path, {
          commandId: id,
          type: 'UPVOTE',
        })
      })
    return { ...hook, confirm }
  }

  it.each([
    ['updated', 3],
    ['old', 2],
  ] as const)(
    'rechecks the hot page until pending clears for %s members',
    async (login, revision) => {
      vi.useFakeTimers()
      const { result, confirm, unmount } = mount()
      expect(fetchPreview).not.toHaveBeenCalled()
      fetchPreview
        .mockResolvedValueOnce(resultOf('old', 2, true))
        .mockResolvedValueOnce(resultOf(login, revision, false))
      confirm('one')
      await advancePolling(100)
      expect(result.current?.upvotePreviewPending).toBe(true)
      await advancePolling(300)
      expect(result.current).toMatchObject({
        latestUpvotedUsers: [{ login }],
        upvotePreviewRevision: revision,
        upvotePreviewPending: false,
      })
      await advancePolling(550)
      expect(fetchPreview).toHaveBeenCalledTimes(2)
      unmount()
    },
  )

  it('cancels an older request and ignores its late pending response', async () => {
    const { result, confirm, unmount } = mount()
    let finish: (value: unknown) => void = () => {}
    fetchPreview
      .mockImplementationOnce(
        () =>
          new Promise((resolve) => {
            finish = resolve
          }),
      )
      .mockResolvedValueOnce(resultOf('newest', 4, false))
    confirm('older')
    await waitFor(() => expect(fetchPreview).toHaveBeenCalledTimes(1))
    const signal = fetchPreview.mock.calls[0][2].signal as AbortSignal
    confirm('newer')
    await waitFor(() => expect(result.current?.upvotePreviewRevision).toBe(4))
    expect(signal.aborted).toBe(true)
    await act(async () => finish(resultOf('late', 2, true)))
    expect(result.current).toMatchObject({
      latestUpvotedUsers: [{ login: 'newest' }],
      upvotePreviewPending: false,
    })
    unmount()
  })

  it('shows the first confirmed emotion on an already mounted article', () => {
    const snapshot = overlayArticlePreviews(
      { ...cached, meta: { ...cached.meta, emotions: [] } },
      [
        {
          type: 'EMOTION',
          emotion: 'HEART',
          commandId: 'first',
          latestUsers: [{ login: 'alice' }],
          previewPending: false,
          previewRevision: 1,
        },
      ],
      { emotionCounts: [{ type: 'HEART', count: 1 }] } as TArticleStats,
    )
    expect(snapshot.meta.emotions).toEqual([
      {
        type: 'HEART',
        count: 1,
        previewRevision: 1,
        previewPending: false,
        latestUsers: [{ login: 'alice' }],
      },
    ])
  })

  it('reads only the confirmed community binding, account and visible page row', async () => {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
    const peer = { ...path, community: 'peer', innerId: '12' }
    const wrapper = ({ children }: { children: ReactNode }) => (
      <QueryClientProvider client={client}>{children}</QueryClientProvider>
    )
    const { rerender, result, unmount } = renderHook(
      ({ account, paths }: { account: string; paths: TArticlePath[] }) =>
        useMemberPreviews(account, paths),
      { wrapper, initialProps: { account: 'actor', paths: [path] } },
    )
    fetchPreview.mockResolvedValue(resultOf('peer-voter', 9, false))
    act(() => requestMemberPreview(client, 'actor', peer, { type: 'UPVOTE', commandId: 'peer' }))
    expect(fetchPreview).not.toHaveBeenCalled()
    rerender({ account: 'other', paths: [path, peer] })
    expect(fetchPreview).not.toHaveBeenCalled()
    rerender({ account: 'actor', paths: [path, peer] })
    await waitFor(() =>
      expect(result.current.get(articlePathKey(peer))?.[0].previewRevision).toBe(9),
    )
    expect(result.current.has(articlePathKey(path))).toBe(false)
    expect(fetchPreview.mock.calls[0][1].article).toEqual(peer)
    unmount()
  })

  it('stops polling as soon as the active view unmounts', async () => {
    vi.useFakeTimers()
    const { result, confirm, unmount } = mount()
    fetchPreview.mockResolvedValue(resultOf('old', 2, true))
    confirm('leaving')
    await advancePolling(100)
    expect(result.current?.upvotePreviewPending).toBe(true)
    unmount()
    await advancePolling(450)
    expect(fetchPreview).toHaveBeenCalledOnce()
  })
})
