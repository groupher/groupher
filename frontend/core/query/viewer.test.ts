import { QueryClient } from '@tanstack/react-query'

import { THREAD } from '~/const/thread'

import { viewerQueryKeys } from './key'
import { cacheArticleInteractionState, viewerQueries } from './viewer'

const { browserGraphQLRequest } = vi.hoisted(() => ({ browserGraphQLRequest: vi.fn() }))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest }))

describe('viewer query factories', () => {
  beforeEach(() => browserGraphQLRequest.mockReset())

  it('loads canonical article viewer state from the batch operation', async () => {
    const state = {
      community: 'home',
      thread: THREAD.DOC,
      innerId: '42',
      viewerHasViewed: true,
    }
    browserGraphQLRequest.mockResolvedValue({ articleViewerStates: [state] })
    const options = viewerQueries.articleStates('alice', [
      { community: 'home', thread: THREAD.DOC, innerId: '42' },
    ])

    await expect(options.queryFn?.({} as never)).resolves.toEqual({
      'home:DOC:42': { articleKey: 'home:DOC:42', viewerHasViewed: true },
    })
    expect(browserGraphQLRequest).toHaveBeenCalledOnce()
  })

  it('owns comment summary and viewer participation state in a viewer-scoped query', async () => {
    const summary = {
      totalCount: 3,
      participantsCount: 1,
      participants: [{ login: 'alice' }],
    }
    browserGraphQLRequest.mockResolvedValue({ commentsState: summary })
    const options = viewerQueries.commentSummary('alice', 'home', THREAD.POST, '42')

    await expect(options.queryFn?.({} as never)).resolves.toEqual(summary)
    expect(options.queryKey).toEqual(['viewer', 'alice', 'comment-summary', 'home:POST:42'])
  })

  it('deduplicates and chunks article paths while keeping one canonical query key', async () => {
    browserGraphQLRequest.mockResolvedValue({ articleViewerStates: [] })
    const paths = Array.from({ length: 101 }, (_, index) => ({
      community: 'home',
      thread: THREAD.POST,
      innerId: String(101 - index),
    }))
    const options = viewerQueries.articleStates('alice', [...paths, paths[0]])

    await options.queryFn?.({} as never)

    expect(browserGraphQLRequest).toHaveBeenCalledTimes(2)
    expect(browserGraphQLRequest.mock.calls[0][1].paths).toHaveLength(100)
    expect(browserGraphQLRequest.mock.calls[1][1].paths).toHaveLength(1)
    expect(options.queryKey).toEqual([
      'viewer',
      'alice',
      'article-state',
      Array.from({ length: 101 }, (_, index) => `home:POST:${index + 1}`).sort((a, b) =>
        a.localeCompare(b),
      ),
    ])
  })

  it('chunks comment ids and returns only viewer-owned fields', async () => {
    browserGraphQLRequest.mockResolvedValue({
      commentViewerStates: [
        {
          innerId: '7',
          viewerHasUpvoted: true,
          emotions: [{ type: 'HEART', viewerHasReacted: true }],
        },
      ],
    })
    const ids = Array.from({ length: 101 }, (_, index) => String(index + 1))
    const options = viewerQueries.commentStates(
      'alice',
      { community: 'home', thread: THREAD.POST, innerId: '42' },
      [...ids, '7'],
    )

    await expect(options.queryFn?.({} as never)).resolves.toMatchObject({
      '7': {
        viewerHasUpvoted: true,
        emotionFlags: { HEART: true },
      },
    })
    expect(browserGraphQLRequest).toHaveBeenCalledTimes(2)
    expect(browserGraphQLRequest.mock.calls[0][1].commentInnerIds).toHaveLength(100)
    expect(browserGraphQLRequest.mock.calls[1][1].commentInnerIds).toHaveLength(1)
  })

  it.each([
    [99, 1],
    [100, 1],
    [101, 2],
  ])(
    'uses the minimum number of cold batches for %i unique comment IDs',
    async (size, batchCount) => {
      browserGraphQLRequest.mockResolvedValue({ commentViewerStates: [] })
      const client = new QueryClient()
      const article = { community: 'home', thread: THREAD.POST, innerId: '42' }
      const ids = Array.from({ length: size }, (_, index) => String(index + 1))
      const options = viewerQueries.commentStates('alice', article, [...ids, '1'])
      await client.fetchQuery(options)
      await client.fetchQuery(viewerQueries.commentStates('alice', article, ids.toReversed()))
      expect(browserGraphQLRequest).toHaveBeenCalledTimes(batchCount)
      const requested = browserGraphQLRequest.mock.calls.flatMap(([, variables]) => {
        expect(variables.commentInnerIds.length).toBeLessThanOrEqual(100)
        return variables.commentInnerIds
      })
      expect(requested.toSorted()).toEqual(ids.toSorted())
      client.clear()
    },
  )

  it('disables comment state requests for guests and empty sets', () => {
    const article = { community: 'home', thread: THREAD.POST, innerId: '42' }
    expect(viewerQueries.commentStates('', article, ['1']).enabled).toBe(false)
    expect(viewerQueries.commentStates('alice', article, []).enabled).toBe(false)
    expect(browserGraphQLRequest).not.toHaveBeenCalled()
  })

  it('functionally applies only newer interaction state without refreshing dataUpdatedAt', () => {
    const queryClient = new QueryClient()
    const key = viewerQueryKeys.articleInteractionStates('alice', ['home:POST:42'])
    const current = {
      articleKey: 'home:POST:42',
      community: 'home',
      thread: THREAD.POST,
      innerId: '42',
      interactionRevision: 2,
      publishedUpvotesCount: 100,
      publishedViewerHasUpvoted: false,
      observedAt: 1,
      viewerHasUpvoted: false,
      viewerHasCollected: false,
      viewerEmotion: null,
    }
    queryClient.setQueryData(key, { 'home:POST:42': current }, { updatedAt: 123 })

    cacheArticleInteractionState(queryClient, 'alice', {
      ...current,
      interactionRevision: 2,
      observedAt: 2,
      viewerHasUpvoted: true,
    })

    expect(
      queryClient.getQueryData<Record<string, typeof current>>(key)?.['home:POST:42'],
    ).toMatchObject({
      interactionRevision: 2,
      viewerHasUpvoted: true,
    })
    cacheArticleInteractionState(queryClient, 'alice', { ...current, observedAt: 1 })
    expect(
      queryClient.getQueryData<Record<string, typeof current>>(key)?.['home:POST:42']
        .viewerHasUpvoted,
    ).toBe(true)
    cacheArticleInteractionState(queryClient, 'alice', { ...current, observedAt: 3 })
    expect(
      queryClient.getQueryData<Record<string, typeof current>>(key)?.['home:POST:42']
        .viewerHasUpvoted,
    ).toBe(false)
    expect(queryClient.getQueryState(key)?.dataUpdatedAt).toBe(123)
  })

  it('merges collection and each emotion published pair independently of the current Fact', () => {
    const client = new QueryClient()
    const key = viewerQueryKeys.articleInteractionStates('alice', ['home:POST:42'])
    const base = {
      articleKey: 'home:POST:42',
      community: 'home',
      thread: THREAD.POST,
      innerId: '42',
      interactionRevision: 2,
      publishedUpvotesCount: 4,
      publishedViewerHasUpvoted: false,
      viewerHasUpvoted: true,
      viewerHasCollected: false,
      observedAt: 1,
      collectRevision: 5,
      publishedCollectsCount: 8,
      publishedViewerHasCollected: true,
      emotionStates: [
        {
          type: 'HEART' as const,
          revision: 4,
          publishedCount: 5,
          viewerHasReacted: true,
          publishedViewerHasReacted: true,
        },
        {
          type: 'BEER' as const,
          revision: 2,
          publishedCount: 3,
          viewerHasReacted: false,
          publishedViewerHasReacted: false,
        },
      ],
    }
    client.setQueryData(key, { [base.articleKey]: base })
    cacheArticleInteractionState(client, 'alice', {
      ...base,
      observedAt: 2,
      viewerHasCollected: true,
      collectRevision: 4,
      publishedCollectsCount: 7,
      emotionStates: [
        { ...base.emotionStates[0], revision: 3, publishedCount: 4, viewerHasReacted: false },
        {
          ...base.emotionStates[1],
          revision: 3,
          publishedCount: 4,
          viewerHasReacted: true,
          publishedViewerHasReacted: true,
        },
      ],
    })
    expect(client.getQueryData<Record<string, typeof base>>(key)?.[base.articleKey]).toMatchObject({
      viewerHasCollected: true,
      collectRevision: 5,
      publishedCollectsCount: 8,
      emotionStates: [
        { type: 'HEART', revision: 4, publishedCount: 5, viewerHasReacted: false },
        { type: 'BEER', revision: 3, publishedCount: 4, viewerHasReacted: true },
      ],
    })
  })
})
