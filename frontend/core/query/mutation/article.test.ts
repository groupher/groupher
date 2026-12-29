import { QueryClient, QueryObserver } from '@tanstack/react-query'

import { THREAD } from '~/const/thread'
import type { TArticle, TPagedPosts } from '~/spec'

import { articleStats, articleStatsBatch } from '../articleStats'
import { articleQueryKeys, viewerQueryKeys } from '../key'
import { articleUpvoteOperation } from './article'
import { articleCollectOperation, setArticleCollected } from './article/collect'
import { articleEmotionOperation, setArticleEmotion } from './article/emotion'
import {
  clearArticleUpvoteReceipts,
  readArticleUpvoteReceipt,
  writeArticleUpvoteReceipt,
} from './articleReceipt'
import { markChange, rollbackChanges } from './optimistic/effects'
import { executeOptimisticOperation } from './optimistic/execute'
import { enqueueOptimisticToggle } from './optimistic/toggle'

const { browserGraphQLRequest } = vi.hoisted(() => ({ browserGraphQLRequest: vi.fn() }))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest }))

const article = {
  id: 'db-1',
  innerId: '42',
  community: { slug: 'home' },
  meta: { thread: THREAD.POST },
} as TArticle

const stats = {
  community: 'home',
  thread: THREAD.POST,
  innerId: '42',
  views: 10,
  viewsRevision: 1,
  upvotesCount: 3,
  commentsCount: 2,
  collectsCount: 0,
  commentsParticipants: [],
  commentsParticipantsCount: 0,
  interactionRevision: 0,
  commentsRevision: 0,
  emotionCounts: [],
  snapshotAt: new Date().toISOString(),
}

const postsKey = articleQueryKeys.pagiPosts({ community: 'home' })
const detailKey = articleQueryKeys.detail('home', THREAD.POST, '42')
const statsKey = articleQueryKeys.stats('home', THREAD.POST, '42')
const viewerKey = viewerQueryKeys.articleInteractionStates('alice', ['home:POST:42'])

const reactionResult = (viewerHasUpvoted: boolean, overrides: Partial<typeof stats> = {}) => ({
  commandId: 'command-1',
  reactionOutcome: 'CHANGED' as const,
  articleStats: {
    ...stats,
    upvotesCount: viewerHasUpvoted ? 4 : 3,
    interactionRevision: stats.interactionRevision + 1,
    ...overrides,
  },
  interactionState: {
    community: 'home',
    thread: THREAD.POST,
    innerId: '42',
    interactionRevision: overrides.interactionRevision ?? stats.interactionRevision + 1,
    publishedUpvotesCount: overrides.upvotesCount ?? (viewerHasUpvoted ? 4 : 3),
    publishedViewerHasUpvoted: viewerHasUpvoted,
    viewerHasUpvoted,
    viewerHasCollected: false,
    viewerEmotion: null,
  },
})

const setupClient = () => {
  const queryClient = new QueryClient()
  queryClient.setQueryData<TPagedPosts>(postsKey, { entries: [article] } as TPagedPosts)
  queryClient.setQueryData(detailKey, article)
  queryClient.setQueryData(statsKey, stats)
  queryClient.setQueryData(viewerKey, {
    'home:POST:42': {
      articleKey: 'home:POST:42',
      community: 'home',
      thread: THREAD.POST,
      innerId: '42',
      interactionRevision: 0,
      publishedUpvotesCount: 3,
      publishedViewerHasUpvoted: false,
      observedAt: 0,
      viewerHasUpvoted: false,
      viewerHasCollected: false,
      viewerEmotion: null,
    },
  })
  return queryClient
}

const executeArticleUpvote = (
  queryClient: QueryClient,
  target: TArticle,
  nextState: boolean,
  accountScope = 'alice',
) =>
  executeOptimisticOperation({
    queryClient,
    accountScope,
    operation: articleUpvoteOperation,
    target,
    input: nextState,
  })

const queueArticleUpvoteToggle = (
  queryClient: QueryClient,
  target: TArticle,
  accountScope = 'alice',
) =>
  enqueueOptimisticToggle({
    queryClient,
    accountScope,
    operation: articleUpvoteOperation,
    target,
  }).promise

describe('article query mutation helpers', () => {
  beforeEach(() => {
    browserGraphQLRequest.mockReset()
    clearArticleUpvoteReceipts('alice')
    clearArticleUpvoteReceipts('bob')
  })

  it.each([true, false])(
    'reconciles a relocated response with new path cached=%s',
    async (cached) => {
      const client = setupClient()
      const newStats = articleQueryKeys.stats('renamed', THREAD.POST, '43')
      const newViewer = viewerQueryKeys.articleInteractionStates('alice', ['renamed:POST:43'])
      const otherViewer = viewerQueryKeys.articleInteractionStates('bob', ['home:POST:42'])
      const oldViewerState = client.getQueryData<Record<string, object>>(viewerKey)!
      client.setQueryData(otherViewer, oldViewerState)
      const oldTicket = ['ticket', 'feedback', 'home', 'board']
      const newTicket = ['ticket', 'feedback', 'renamed', 'board']
      const unrelatedTicket = ['ticket', 'feedback', 'other', 'board']
      for (const key of [oldTicket, newTicket, unrelatedTicket]) client.setQueryData(key, [])
      const oldPreview = ['reaction-member-preview-requests', 'alice', 'home:POST:42']
      client.setQueryData(oldPreview, [{ type: 'UPVOTE', commandId: 'old' }])

      if (cached) {
        client.setQueryData(newStats, { ...stats, community: 'renamed', innerId: '43' })
        client.setQueryData(newViewer, {
          'renamed:POST:43': {
            ...oldViewerState['home:POST:42'],
            articleKey: 'renamed:POST:43',
            community: 'renamed',
            innerId: '43',
          },
        })
      }

      writeArticleUpvoteReceipt({
        accountScope: 'alice',
        entityKey: 'home:POST:42',
        commandId: 'old',
        viewerHasUpvoted: false,
        interactionRevision: 0,
        publishedUpvotesCount: 3,
        publishedViewerHasUpvoted: false,
        observedAt: 1,
      })
      const result = reactionResult(true, { community: 'renamed', innerId: '43' })
      result.interactionState = { ...result.interactionState, community: 'renamed', innerId: '43' }
      browserGraphQLRequest.mockResolvedValue({ upvotePost: { ...result, previewRequested: true } })

      await executeArticleUpvote(client, article, true)

      expect(client.getQueryData(statsKey)).toBeUndefined()
      expect(client.getQueryData(viewerKey)).toEqual({})
      expect(client.getQueryState(statsKey)?.isInvalidated).toBe(true)
      expect(client.getQueryState(viewerKey)?.isInvalidated).toBe(true)
      expect(client.getQueryState(oldTicket)?.isInvalidated).toBe(true)
      expect(client.getQueryState(newTicket)?.isInvalidated).toBe(true)
      expect(client.getQueryState(unrelatedTicket)?.isInvalidated).toBe(false)
      expect(client.getQueryData(otherViewer)).toEqual(oldViewerState)
      expect(readArticleUpvoteReceipt('alice', 'home:POST:42')).toBeNull()
      expect(
        readArticleUpvoteReceipt('alice', 'renamed:POST:43')?.viewerState.viewerHasUpvoted,
      ).toBe(true)
      expect(client.getQueryData(oldPreview)).toEqual([])
      expect(
        client.getQueryData(['reaction-member-preview-requests', 'alice', 'renamed:POST:43']),
      ).toHaveLength(1)
      if (cached) {
        expect(client.getQueryData(newStats)).toMatchObject({
          upvotesCount: 4,
          interactionRevision: 1,
        })
        expect(client.getQueryData(newViewer)).toMatchObject({
          'renamed:POST:43': { viewerHasUpvoted: true, interactionRevision: 1 },
        })
      } else {
        expect(client.getQueryData(newStats)).toBeUndefined()
        expect(client.getQueryData(newViewer)).toBeUndefined()
      }
    },
  )

  it('fences old detail, batch and viewer responses started during a relocating mutation', async () => {
    const client = setupClient()
    const oldBatch = articleQueryKeys.statsBatch('home', THREAD.POST, ['7', '42'])
    const other = { ...stats, innerId: '7' }
    const newerOther = { ...other, upvotesCount: 10, interactionRevision: 7 }
    client.setQueryData(oldBatch, [other, stats])
    const oldViewer = client.getQueryData(viewerKey)
    const delayed: Array<() => void> = []
    const fresh: Array<() => void> = []

    const observe = (queryKey: readonly unknown[], stale: unknown, current: unknown) => {
      const queryFn = vi
        .fn()
        .mockImplementationOnce(() => new Promise((resolve) => delayed.push(() => resolve(stale))))
        .mockImplementationOnce(() => new Promise((resolve) => fresh.push(() => resolve(current))))
      const observer = new QueryObserver(client, {
        queryKey,
        queryFn,
        enabled: false,
        retry: false,
      })
      const unsubscribe = observer.subscribe(() => {})
      return { observer, queryFn, unsubscribe }
    }

    const details = observe(statsKey, { ...stats, upvotesCount: 99 }, null)
    const batch = observe(oldBatch, [other, stats], [newerOther])
    const viewer = observe(viewerKey, oldViewer, {})
    const observers = [details, batch, viewer]
    let confirm: (value: unknown) => void = () => undefined
    browserGraphQLRequest.mockImplementationOnce(
      () =>
        new Promise((resolve) => {
          confirm = resolve
        }),
    )

    try {
      const mutation = executeArticleUpvote(client, article, true)
      await vi.waitFor(() => expect(browserGraphQLRequest).toHaveBeenCalledOnce())
      for (const { observer } of observers) {
        observer.setOptions({ ...observer.options, enabled: true, staleTime: Infinity })
        void observer.refetch()
      }
      await vi.waitFor(() => expect(delayed).toHaveLength(3))
      client.setQueryData(oldBatch, [newerOther, stats])

      const result = reactionResult(true, { community: 'renamed', innerId: '43' })
      result.interactionState = { ...result.interactionState, community: 'renamed', innerId: '43' }
      confirm({ upvotePost: result })
      await mutation
      delayed.forEach((resolve) => resolve())
      await vi.waitFor(() => expect(fresh).toHaveLength(3))
      expect(client.getQueryData(statsKey)).toBeUndefined()
      expect(client.getQueryState(statsKey)?.status).toBe('pending')
      expect(client.getQueryData(oldBatch)).toEqual([newerOther])
      expect(client.getQueryData(viewerKey)).toEqual({})
      fresh.forEach((resolve) => resolve())
      await vi.waitFor(() => expect(details.observer.getCurrentResult().fetchStatus).toBe('idle'))
      expect(client.getQueryData(oldBatch)).toEqual([newerOther])
      expect(client.getQueryData(viewerKey)).toEqual({})
    } finally {
      for (const { unsubscribe } of observers) unsubscribe()
      client.clear()
    }
  })

  it('recovers a lost upvote confirmation with the same identity and registers its preview once', async () => {
    const client = setupClient()
    browserGraphQLRequest
      .mockRejectedValueOnce(new TypeError('fetch failed'))
      .mockResolvedValueOnce({ upvotePost: { ...reactionResult(true), previewRequested: true } })

    await executeArticleUpvote(client, article, true)
    const [lost, recovered] = browserGraphQLRequest.mock.calls
    expect(recovered[1]).toEqual(lost[1])
    expect(recovered[2]).toEqual({ accountScope: 'alice' })
    expect(
      client.getQueryData(['reaction-member-preview-requests', 'alice', 'home:POST:42']),
    ).toHaveLength(1)
  })

  it('reconciles a lost confirmation across loaded pages without changing another viewer', async () => {
    const client = setupClient()
    const firstPage = articleQueryKeys.statsBatch('home', THREAD.POST, ['7', '42'])
    const secondPage = articleQueryKeys.statsBatch('home', THREAD.POST, ['42', '73'])
    const otherViewer = viewerQueryKeys.articleInteractionStates('bob', ['home:POST:42'])
    const otherState = client.getQueryData(viewerKey)
    const firstNeighbor = { ...stats, innerId: '7', upvotesCount: 12 }
    const secondNeighbor = { ...stats, innerId: '73', upvotesCount: 8 }
    client.setQueryData(firstPage, [firstNeighbor, stats])
    client.setQueryData(secondPage, [stats, secondNeighbor])
    client.setQueryData(otherViewer, otherState)

    browserGraphQLRequest
      .mockRejectedValueOnce(new TypeError('fetch failed'))
      .mockResolvedValueOnce({ upvotePost: reactionResult(true) })

    await executeArticleUpvote(client, article, true)

    const [lost, retried] = browserGraphQLRequest.mock.calls
    expect(retried[1]).toEqual(lost[1])
    const confirmed = client.getQueryData<typeof stats>(statsKey)
    expect(confirmed).toMatchObject({ upvotesCount: 4, interactionRevision: 1 })
    expect(client.getQueryData(firstPage)).toEqual([firstNeighbor, confirmed])
    expect(client.getQueryData(secondPage)).toEqual([confirmed, secondNeighbor])
    expect(client.getQueryData(viewerKey)).toMatchObject({
      'home:POST:42': { viewerHasUpvoted: true, publishedUpvotesCount: 4 },
    })
    expect(client.getQueryData(otherViewer)).toEqual(otherState)
    expect(readArticleUpvoteReceipt('bob', 'home:POST:42')).toBeNull()
    client.clear()
  })

  it('retains an unresolved ID across attempts and discards a definitively rejected ID', async () => {
    const client = setupClient()
    browserGraphQLRequest
      .mockRejectedValueOnce(new TypeError('fetch failed'))
      .mockRejectedValueOnce(new TypeError('still offline'))
    await expect(executeArticleUpvote(client, article, true)).rejects.toThrow('still offline')
    const original = browserGraphQLRequest.mock.calls[0][1].commandId
    const denied = { errors: [{ extensions: { code: 4301 } }] }
    browserGraphQLRequest.mockRejectedValueOnce(denied)
    await expect(executeArticleUpvote(setupClient(), article, true)).rejects.toBe(denied)
    expect(browserGraphQLRequest.mock.calls[2][1].commandId).toBe(original)
    browserGraphQLRequest.mockResolvedValueOnce({ upvotePost: reactionResult(true) })
    await executeArticleUpvote(client, article, true)
    expect(browserGraphQLRequest.mock.calls[3][1].commandId).not.toBe(original)
  })

  it('applies committed ArticleStats and interaction state from the mutation payload', async () => {
    const queryClient = setupClient()
    browserGraphQLRequest.mockResolvedValue({
      upvotePost: reactionResult(true),
    })

    await executeArticleUpvote(queryClient, article, true)

    expect(queryClient.getQueryData<typeof stats>(statsKey)?.upvotesCount).toBe(4)
    expect(readArticleUpvoteReceipt('alice', 'home:POST:42')?.viewerState.viewerHasUpvoted).toBe(
      true,
    )
    expect(
      queryClient.getQueryData<Record<string, { viewerHasUpvoted: boolean }>>(viewerKey)?.[
        'home:POST:42'
      ].viewerHasUpvoted,
    ).toBe(true)
  })

  it('keeps the private revision on receipts when post-commit owner reads are skewed', async () => {
    const queryClient = setupClient()
    const result = reactionResult(true, { interactionRevision: 21 })
    result.interactionState.interactionRevision = 20
    browserGraphQLRequest.mockResolvedValue({ upvotePost: result })

    await executeArticleUpvote(queryClient, article, true)

    expect(queryClient.getQueryData<typeof stats>(statsKey)?.interactionRevision).toBe(21)
    expect(
      queryClient.getQueryData<Record<string, { interactionRevision: number }>>(viewerKey)?.[
        'home:POST:42'
      ].interactionRevision,
    ).toBe(20)
    expect(readArticleUpvoteReceipt('alice', 'home:POST:42')?.interactionRevision).toBe(20)
  })

  it('cancels only private interaction queries that contain the target path', () => {
    const queryClient = setupClient()
    const targetBatch = articleQueryKeys.statsBatch('home', THREAD.POST, ['7', '42'])
    const unrelatedStats = articleQueryKeys.stats('home', THREAD.POST, '7')
    const unrelatedBatch = articleQueryKeys.statsBatch('acme', THREAD.POST, ['42'])
    const targetViewerBatch = viewerQueryKeys.articleInteractionStates('alice', [
      'home:POST:7',
      'home:POST:42',
    ])
    const unrelatedViewerBatch = viewerQueryKeys.articleInteractionStates('alice', ['home:POST:7'])

    queryClient.setQueryData(targetBatch, [stats])
    queryClient.setQueryData(unrelatedStats, { ...stats, innerId: '7' })
    queryClient.setQueryData(unrelatedBatch, [{ ...stats, community: 'acme' }])
    queryClient.setQueryData(targetViewerBatch, {})
    queryClient.setQueryData(unrelatedViewerBatch, {})

    const targets = articleUpvoteOperation.queriesToCancel(
      { queryClient, accountScope: 'alice', commandId: 'command-1' },
      article,
    )
    const keys = targets.map(({ queryKey }) => queryKey)

    expect(keys).not.toContainEqual(statsKey)
    expect(keys).not.toContainEqual(targetBatch)
    expect(keys).toContainEqual(viewerKey)
    expect(keys).toContainEqual(targetViewerBatch)
    expect(keys).not.toContainEqual(unrelatedStats)
    expect(keys).not.toContainEqual(unrelatedBatch)
    expect(keys).not.toContainEqual(unrelatedViewerBatch)
  })

  it('does not write aggregate fields into the Article content cache', async () => {
    const queryClient = setupClient()
    browserGraphQLRequest.mockResolvedValue({
      upvotePost: reactionResult(true, { upvotesCount: 9, interactionRevision: 12 }),
    })

    await executeArticleUpvote(queryClient, article, true)

    expect(queryClient.getQueryData<typeof stats>(statsKey)?.upvotesCount).toBe(9)
    expect(queryClient.getQueryData<TArticle>(detailKey)).toEqual(article)
  })

  it('does not execute an already-confirmed set-state intent', async () => {
    const queryClient = setupClient()
    queryClient.setQueryData(viewerKey, {
      'home:POST:42': {
        articleKey: 'home:POST:42',
        community: 'home',
        thread: THREAD.POST,
        innerId: '42',
        interactionRevision: 1,
        viewerHasUpvoted: true,
        viewerHasCollected: false,
        viewerEmotion: null,
      },
    })

    const handle = enqueueOptimisticToggle({
      queryClient,
      accountScope: 'alice',
      operation: articleUpvoteOperation,
      target: article,
      next: true,
    })
    expect(handle.created).toBe(false)
    await expect(handle.promise).resolves.toBeUndefined()

    expect(browserGraphQLRequest).not.toHaveBeenCalled()
    expect(queryClient.getQueryData<TArticle>(detailKey)).toEqual(article)
  })

  it('rolls back viewer state and refetches the public count on failure', async () => {
    const queryClient = setupClient()
    const statsQuery = vi.fn(async () => stats)
    const observer = new QueryObserver(queryClient, {
      ...articleStats(queryClient, 'home', THREAD.POST, '42'),
      queryFn: statsQuery,
      staleTime: Number.POSITIVE_INFINITY,
    })
    const unsubscribe = observer.subscribe(() => undefined)
    const requestError = new Error('network')
    browserGraphQLRequest.mockImplementationOnce(() => {
      throw requestError
    })

    try {
      await expect(executeArticleUpvote(queryClient, article, true)).rejects.toBe(requestError)
      expect(requestError.message).toBe('network')
    } finally {
      unsubscribe()
    }

    expect(statsQuery).toHaveBeenCalledOnce()
    expect(queryClient.getQueryData<typeof stats>(statsKey)?.upvotesCount).toBe(3)
    expect(
      queryClient.getQueryData<Record<string, { viewerHasUpvoted: boolean }>>(viewerKey)?.[
        'home:POST:42'
      ].viewerHasUpvoted,
    ).toBe(false)
  })

  it('uses the current cached revision instead of a stale Article prop for optimistic count', async () => {
    const queryClient = setupClient()
    const current = {
      ...article,
    }
    const currentStats = { ...stats, upvotesCount: 20 }
    queryClient.setQueryData(postsKey, { entries: [current] } as TPagedPosts)
    queryClient.setQueryData(detailKey, current)
    queryClient.setQueryData(statsKey, currentStats)
    writeArticleUpvoteReceipt({
      accountScope: 'alice',
      entityKey: 'home:POST:42',
      commandId: 'old-confirmation',
      viewerHasUpvoted: false,
      publishedUpvotesCount: 3,
      publishedViewerHasUpvoted: false,
      observedAt: 1,
      interactionRevision: 42,
    })
    browserGraphQLRequest.mockResolvedValue({
      upvotePost: reactionResult(true, { upvotesCount: 21, interactionRevision: 44 }),
    })

    await executeArticleUpvote(queryClient, article, true)

    expect(queryClient.getQueryData<typeof stats>(statsKey)?.upvotesCount).toBe(21)
    expect(readArticleUpvoteReceipt('alice', 'home:POST:42')?.interactionRevision).toBe(44)
  })

  it('does not restore an older optimistic value after a newer operation owns the field', () => {
    const queryClient = setupClient()
    const firstContext = { queryClient, accountScope: 'alice', commandId: 'op-first' }
    const secondContext = { queryClient, accountScope: 'alice', commandId: 'op-second' }
    const first = articleUpvoteOperation.prepare(firstContext, article, true)
    for (const change of first.changes) markChange(queryClient, change)
    for (const change of first.changes) change.commit()
    const second = articleUpvoteOperation.prepare(secondContext, article, false)
    for (const change of second.changes) markChange(queryClient, change)
    for (const change of second.changes) change.commit()

    rollbackChanges(queryClient, first.changes)

    expect(queryClient.getQueryData<typeof stats>(statsKey)?.upvotesCount).toBe(3)
    expect(
      queryClient.getQueryData<Record<string, { viewerHasUpvoted: boolean }>>(viewerKey)?.[
        'home:POST:42'
      ].viewerHasUpvoted,
    ).toBe(false)
  })

  it('does not restore viewer state after its private observation advances', () => {
    const queryClient = setupClient()
    const context = { queryClient, accountScope: 'alice', commandId: 'op-stale-viewer' }
    const plan = articleUpvoteOperation.prepare(context, article, true)
    for (const change of plan.changes) markChange(queryClient, change)
    for (const change of plan.changes) change.commit()

    queryClient.setQueryData<Record<string, TArticleInteractionState>>(viewerKey, (current) => ({
      ...current,
      'home:POST:42': {
        ...current!['home:POST:42'],
        interactionRevision: 2,
        observedAt: 2,
        viewerHasUpvoted: true,
      },
    }))
    rollbackChanges(queryClient, plan.changes)

    expect(
      queryClient.getQueryData<Record<string, TArticleInteractionState>>(viewerKey)?.[
        'home:POST:42'
      ],
    ).toMatchObject({ interactionRevision: 2, viewerHasUpvoted: true })
  })

  it('keeps the active public count while optimistically updating private viewer state', async () => {
    const queryClient = setupClient()
    const observer = new QueryObserver(queryClient, {
      ...articleStats(queryClient, 'home', THREAD.POST, '42'),
      queryFn: async () => stats,
      staleTime: Number.POSITIVE_INFINITY,
    })
    const unsubscribe = observer.subscribe(() => undefined)
    let resolveRequest: (value: unknown) => void = () => undefined
    browserGraphQLRequest.mockImplementationOnce(
      () =>
        new Promise((resolve) => {
          resolveRequest = resolve
        }),
    )

    try {
      const pending = executeArticleUpvote(queryClient, article, true)

      await vi.waitFor(() => {
        expect(queryClient.getQueryData<typeof stats>(statsKey)?.upvotesCount).toBe(3)
        expect(
          queryClient.getQueryData<Record<string, { viewerHasUpvoted: boolean }>>(viewerKey)?.[
            'home:POST:42'
          ].viewerHasUpvoted,
        ).toBe(true)
      })

      resolveRequest({ upvotePost: reactionResult(true) })
      await pending
    } finally {
      unsubscribe()
    }

    expect(queryClient.getQueryData<typeof stats>(statsKey)?.upvotesCount).toBe(4)
  })

  it('does not optimistically modify any public entry in an active stats batch', () => {
    const queryClient = setupClient()
    const batchKey = articleQueryKeys.statsBatch('home', THREAD.POST, ['7', '42'])
    const otherStats = { ...stats, innerId: '7', upvotesCount: 8 }
    queryClient.setQueryData(batchKey, [otherStats, stats])
    const observer = new QueryObserver(queryClient, {
      ...articleStatsBatch(queryClient, 'home', THREAD.POST, ['7', '42']),
      queryFn: async () => [otherStats, stats],
      staleTime: Number.POSITIVE_INFINITY,
    })
    const unsubscribe = observer.subscribe(() => undefined)
    const context = { queryClient, accountScope: 'alice', commandId: 'op-batch-count' }

    const plan = articleUpvoteOperation.prepare(context, article, true)
    for (const change of plan.changes) markChange(queryClient, change)
    for (const change of plan.changes) change.commit()
    unsubscribe()

    const batch = queryClient.getQueryData<(typeof stats)[]>(batchKey)

    expect(batch?.find(({ innerId }) => innerId === '42')?.upvotesCount).toBe(3)
    expect(batch?.find(({ innerId }) => innerId === '7')?.upvotesCount).toBe(8)
  })

  it('marks inactive public authority stale after the private mutation fails', async () => {
    const queryClient = setupClient()
    const statsQuery = vi.fn(async () => stats)
    const observer = new QueryObserver(queryClient, {
      ...articleStats(queryClient, 'home', THREAD.POST, '42'),
      queryFn: statsQuery,
      staleTime: Number.POSITIVE_INFINITY,
    })
    const unsubscribe = observer.subscribe(() => undefined)
    let rejectRequest: (reason: Error) => void = () => undefined
    browserGraphQLRequest.mockImplementationOnce(
      () =>
        new Promise((_resolve, reject) => {
          rejectRequest = reject
        }),
    )
    const pending = executeArticleUpvote(queryClient, article, true)

    await vi.waitFor(() => expect(browserGraphQLRequest).toHaveBeenCalledOnce())
    expect(queryClient.getQueryData<typeof stats>(statsKey)?.upvotesCount).toBe(3)
    unsubscribe()
    const requestError = new Error('network')
    rejectRequest(requestError)

    await expect(pending).rejects.toBe(requestError)
    expect(requestError.message).toBe('network')
    expect(queryClient.getQueryState(statsKey)?.isInvalidated).toBe(true)

    const remount = new QueryObserver(queryClient, {
      ...articleStats(queryClient, 'home', THREAD.POST, '42'),
      queryFn: statsQuery,
      staleTime: Number.POSITIVE_INFINITY,
    })
    const unsubscribeRemount = remount.subscribe(() => undefined)
    try {
      await vi.waitFor(() => expect(statsQuery).toHaveBeenCalledOnce())
      await vi.waitFor(() => expect(remount.getCurrentResult().fetchStatus).toBe('idle'))
      await vi.waitFor(() =>
        expect(queryClient.getQueryData<typeof stats>(statsKey)?.upvotesCount).toBe(3),
      )
    } finally {
      unsubscribeRemount()
    }
  })

  it('keeps the public count for an optimistic undo intent', () => {
    const queryClient = setupClient()
    queryClient.setQueryData(viewerKey, {
      'home:POST:42': {
        articleKey: 'home:POST:42',
        community: 'home',
        thread: THREAD.POST,
        innerId: '42',
        interactionRevision: 1,
        viewerHasUpvoted: true,
        viewerHasCollected: false,
        viewerEmotion: null,
      },
    })
    const observer = new QueryObserver(queryClient, {
      queryKey: statsKey,
      queryFn: async () => stats,
      staleTime: Number.POSITIVE_INFINITY,
    })
    const unsubscribe = observer.subscribe(() => undefined)

    const plan = articleUpvoteOperation.prepare(
      { queryClient, accountScope: 'alice', commandId: 'op-undo-count' },
      article,
      false,
    )
    for (const change of plan.changes) markChange(queryClient, change)
    for (const change of plan.changes) change.commit()
    unsubscribe()

    expect(queryClient.getQueryData<typeof stats>(statsKey)?.upvotesCount).toBe(3)
    expect(
      queryClient.getQueryData<Record<string, { viewerHasUpvoted: boolean }>>(viewerKey)?.[
        'home:POST:42'
      ].viewerHasUpvoted,
    ).toBe(false)
  })

  it('uses the Doc mutation branch for Doc articles', async () => {
    const docArticle = {
      ...article,
      meta: { thread: THREAD.DOC },
    } as TArticle
    const queryClient = new QueryClient()
    const docKey = articleQueryKeys.detail('home', THREAD.DOC, '42')
    queryClient.setQueryData(docKey, docArticle)
    browserGraphQLRequest.mockResolvedValue({
      upvoteDoc: reactionResult(true),
    })

    await expect(executeArticleUpvote(queryClient, docArticle, true)).resolves.toBeDefined()

    expect(browserGraphQLRequest).toHaveBeenCalledOnce()
    expect(queryClient.getQueryData<typeof stats>(statsKey)?.upvotesCount).toBeUndefined()
  })

  it('coalesces rapid toggles to the last intent and removes command mutations', async () => {
    const queryClient = setupClient()
    browserGraphQLRequest
      .mockResolvedValueOnce({
        upvotePost: reactionResult(true),
      })
      .mockResolvedValueOnce({
        undoUpvotePost: reactionResult(false, { interactionRevision: 2 }),
      })

    const first = queueArticleUpvoteToggle(queryClient, article)
    const second = queueArticleUpvoteToggle(queryClient, article)
    await Promise.all([first, second])

    expect(browserGraphQLRequest).toHaveBeenCalledTimes(2)
    expect(queryClient.getQueryData<typeof stats>(statsKey)?.upvotesCount).toBe(3)
    expect(
      queryClient.getQueryData<Record<string, { viewerHasUpvoted: boolean }>>(viewerKey)?.[
        'home:POST:42'
      ].viewerHasUpvoted,
    ).toBe(false)
    expect(queryClient.getMutationCache().getAll()).toHaveLength(0)
  })

  it('collapses three rapid toggles into the first in-flight target', async () => {
    const queryClient = setupClient()
    browserGraphQLRequest.mockResolvedValue({
      upvotePost: reactionResult(true),
    })

    const first = queueArticleUpvoteToggle(queryClient, article)
    const second = queueArticleUpvoteToggle(queryClient, article)
    const third = queueArticleUpvoteToggle(queryClient, article)
    await Promise.all([first, second, third])

    expect(browserGraphQLRequest).toHaveBeenCalledOnce()
    expect(queryClient.getQueryData<typeof stats>(statsKey)?.upvotesCount).toBe(4)
    expect(queryClient.getMutationCache().getAll()).toHaveLength(0)
  })

  it('keeps in-flight intents isolated by viewer', async () => {
    const queryClient = setupClient()
    browserGraphQLRequest.mockResolvedValue({
      upvotePost: reactionResult(true),
    })

    await Promise.all([
      queueArticleUpvoteToggle(queryClient, article, 'alice'),
      queueArticleUpvoteToggle(queryClient, article, 'bob'),
    ])

    expect(browserGraphQLRequest).toHaveBeenCalledTimes(2)
  })

  it('applies collect stats and interaction state from the dedicated payload', async () => {
    const queryClient = setupClient()
    browserGraphQLRequest.mockResolvedValue({
      addToCollect: {
        ...reactionResult(true, { collectsCount: 1, interactionRevision: 1 }),
        folder: { id: 'folder-1', title: 'Saved' },
        interactionState: {
          ...reactionResult(true).interactionState,
          viewerHasUpvoted: false,
          viewerHasCollected: true,
        },
      },
    })

    const result = await setArticleCollected(
      queryClient,
      'alice',
      article,
      'folder-1',
      true,
      'collect-command',
    )

    expect(result.folder).toMatchObject({ id: 'folder-1' })
    expect(queryClient.getQueryData<typeof stats>(statsKey)?.collectsCount).toBe(1)
    expect(
      queryClient.getQueryData<Record<string, { viewerHasCollected: boolean }>>(viewerKey)?.[
        'home:POST:42'
      ].viewerHasCollected,
    ).toBe(true)
  })

  it('applies emotion stats and interaction state from the dedicated payload', async () => {
    const queryClient = setupClient()
    browserGraphQLRequest.mockResolvedValue({
      emotionToPost: {
        ...reactionResult(false, {
          emotionCounts: [{ type: 'HEART', count: 1 }],
          interactionRevision: 1,
        }),
        interactionState: {
          ...reactionResult(false).interactionState,
          viewerEmotion: 'HEART',
        },
      },
    })

    await setArticleEmotion(queryClient, 'alice', article, 'HEART', true, 'emotion-command')

    expect(queryClient.getQueryData<typeof stats>(statsKey)?.emotionCounts).toEqual([
      { type: 'HEART', count: 1 },
    ])
    expect(
      queryClient.getQueryData<Record<string, { viewerEmotion: string | null }>>(viewerKey)?.[
        'home:POST:42'
      ].viewerEmotion,
    ).toBe('HEART')
  })

  it('includes private interaction state in emotion authority targets', () => {
    const queryClient = setupClient()
    const targets = articleEmotionOperation.authorityTargets(
      { queryClient, accountScope: 'alice', commandId: 'emotion-targets' },
      { article, emotion: 'heart' },
      true,
    )

    expect(targets.map(({ queryKey }) => queryKey)).toContainEqual(viewerKey)
  })

  it('cancels private interaction reads before emotion reconciliation', () => {
    const queryClient = setupClient()
    const targets = articleEmotionOperation.queriesToCancel(
      { queryClient, accountScope: 'alice', commandId: 'emotion-cancel' },
      { article, emotion: 'heart' },
    )

    expect(targets.map(({ queryKey }) => queryKey)).toContainEqual(viewerKey)
  })

  it('includes private interaction state in collect authority targets', () => {
    const queryClient = setupClient()
    const targets = articleCollectOperation.authorityTargets(
      { queryClient, accountScope: 'alice', commandId: 'collect-targets' },
      { article, folderId: 'folder-1' },
      true,
    )

    expect(targets.map(({ queryKey }) => queryKey)).toContainEqual(viewerKey)
  })
})
