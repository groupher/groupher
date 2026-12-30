import { act, renderHook } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'

import { GraphQLRequestError } from '~/graphql/client'
import S from '~/unit/DsbThread/schema/docs'

import usePublishQueue from './usePublishQueue'

const mocks = vi.hoisted(() => ({
  request: vi.fn(),
  toast: vi.fn(),
  refetch: vi.fn(),
  reloadDocDraft: vi.fn(),
  reloadSideTree: vi.fn(),
  setPublishRuntime: vi.fn(),
  queue: {
    revision: 4,
    approvalRequired: false,
    approvalStatus: null as 'PENDING' | 'APPROVED' | null,
    articles: [] as { articleId: string; title: string; workingCopyId: string; revision: number }[],
    treeChanges: [] as { nodeId: string; changeType: string }[],
  },
  dirty: false,
  draft: { id: 'doc', workingCopyRevision: 7 },
}))

vi.mock('../../Editor/collection', () => ({ default: () => 'collection-a' }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'user:owner' }) }))
vi.mock('@tanstack/react-query', () => ({
  useQuery: () => ({
    data: { docsPublishQueue: mocks.queue },
    refetch: mocks.refetch,
    error: null,
  }),
}))
vi.mock('~/query', () => ({ graphqlQueryOptions: vi.fn() }))
vi.mock('~/hooks/useEvent', () => ({ default: vi.fn() }))
vi.mock('~/graphql/client', async (importOriginal) => ({
  ...(await importOriginal<typeof import('~/graphql/client')>()),
  browserGraphQLRequest: mocks.request,
}))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ slug: 'home' }) }))
vi.mock('~/ui/Toaster', () => ({ toast: mocks.toast }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('../../Editor/store/hooks', () => ({
  default: () => ({
    docDraftInfo: mocks.draft,
    publishView: { isDirty: mocks.dirty, isSaving: false },
    reloadDocDraft: mocks.reloadDocDraft,
    reloadSideTree: mocks.reloadSideTree,
    setPublishRuntime: mocks.setPublishRuntime,
  }),
}))

const impact = {
  token: 'impact-a',
  public: true,
  willBePublic: false,
  articleIds: ['doc'],
  locations: ['Home / SDK'],
}

describe('Docs publish queue', () => {
  beforeEach(() => {
    mocks.request.mockReset().mockResolvedValue({})
    mocks.refetch.mockReset().mockResolvedValue({})
    mocks.reloadDocDraft.mockReset()
    mocks.reloadSideTree.mockReset()
    mocks.queue = {
      revision: 4,
      approvalRequired: false,
      approvalStatus: null,
      articles: [],
      treeChanges: [],
    }
    mocks.dirty = false
    mocks.draft = { id: 'doc', workingCopyRevision: 7 }
  })

  it('stages explicit navigation in an empty queue without a selected draft', async () => {
    mocks.draft = { id: '', workingCopyRevision: 0 }
    const view = renderHook(() => usePublishQueue())
    await act(async () => view.result.current.enqueueNavigation(11, ['pin', 'link']))
    expect(mocks.request).toHaveBeenCalledExactlyOnceWith(S.enqueueDocsNavigation, {
      community: 'home',
      collectionId: 'collection-a',
      treeRevision: 11,
      queueRevision: 4,
      nodeIds: ['pin', 'link'],
      commandId: expect.any(String),
    })
    expect(mocks.refetch).toHaveBeenCalledOnce()
    expect(mocks.reloadSideTree).toHaveBeenCalledOnce()
    expect(mocks.reloadDocDraft).not.toHaveBeenCalled()
  })

  it.each([
    ['docs_navigation_already_queued', 'already_queued'],
    ['docs_navigation_parent_missing', 'parent_missing'],
    ['docs_navigation_order_conflict', 'order_conflict'],
    ['docs_navigation_target_missing', 'target_missing'],
    ['unrecognized', 'failed'],
  ])('localizes navigation failures without exposing %s', async (reasonCode, key) => {
    mocks.request.mockRejectedValueOnce(
      new GraphQLRequestError(new Response(), [
        { extensions: { reasonCode }, message: 'private detail' },
      ]),
    )
    const view = renderHook(() => usePublishQueue())
    await act(async () => view.result.current.enqueueNavigation(11, ['pin']))
    expect(mocks.toast).toHaveBeenCalledWith('dsb.doc.queue.navigation_' + key, 'error')
    expect(mocks.refetch).toHaveBeenCalledOnce()
  })

  it('does not stage empty or unsaved navigation selections', async () => {
    const view = renderHook(() => usePublishQueue())
    await act(async () => view.result.current.enqueueNavigation(11, []))
    mocks.dirty = true
    view.rerender()
    await act(async () => view.result.current.enqueueNavigation(11, ['pin']))
    expect(mocks.request).not.toHaveBeenCalled()
  })

  it('enqueues the saved default revision with the queue revision', async () => {
    const view = renderHook(() => usePublishQueue())
    await act(async () => view.result.current.enqueue())
    expect(mocks.request).toHaveBeenCalledWith(
      S.enqueueDocs,
      expect.objectContaining({
        community: 'home',
        collectionId: 'collection-a',
        queueRevision: 4,
        entries: [{ articleId: 'doc', defaultRevision: 7 }],
        commandId: expect.any(String),
      }),
    )
  })

  it('releases the entire queue and reloads the aligned default copy', async () => {
    mocks.request.mockResolvedValueOnce({ docsImpact: { ...impact, token: null } })
    mocks.queue.articles = [{ articleId: 'doc', workingCopyId: 'copy', revision: 1, title: 'Doc' }]
    const view = renderHook(() => usePublishQueue())
    await act(async () => view.result.current.release())
    expect(mocks.request).toHaveBeenCalledWith(
      S.releaseDocsQueue,
      expect.objectContaining({
        community: 'home',
        collectionId: 'collection-a',
        queueRevision: 4,
      }),
      { accountScope: 'user:owner' },
    )
    expect(mocks.reloadDocDraft).toHaveBeenCalledOnce()
    expect(mocks.reloadSideTree).toHaveBeenCalledOnce()
  })

  describe('release impact', () => {
    beforeEach(() => {
      mocks.queue.articles = [
        { articleId: 'doc', workingCopyId: 'copy', revision: 1, title: 'Doc' },
      ]
      mocks.request.mockResolvedValueOnce({ docsImpact: impact })
    })

    it('previews the selected collection and cancels without publishing', async () => {
      const view = renderHook(() => usePublishQueue())
      await act(async () => view.result.current.release())
      expect(mocks.request).toHaveBeenCalledWith(
        S.docsImpact,
        { community: 'home', collectionId: 'collection-a' },
        { accountScope: 'user:owner' },
      )
      expect(view.result.current.pendingRelease?.impact).toEqual(impact)
      act(() => view.result.current.cancelRelease())
      await act(async () => view.result.current.confirmRelease())
      expect(view.result.current.pendingRelease).toBeNull()
      expect(mocks.request).toHaveBeenCalledOnce()
    })

    it('sends one mutation with the confirmed token even on a double click', async () => {
      const view = renderHook(() => usePublishQueue())
      await act(async () => view.result.current.release())
      await act(async () => {
        await Promise.all([
          view.result.current.confirmRelease(),
          view.result.current.confirmRelease(),
        ])
      })
      expect(mocks.request).toHaveBeenCalledTimes(2)
      expect(mocks.request).toHaveBeenLastCalledWith(
        S.releaseDocsQueue,
        expect.objectContaining({ impactToken: impact.token, queueRevision: 4 }),
        { accountScope: 'user:owner' },
      )
      expect(view.result.current.pendingRelease).toBeNull()
    })

    it('refreshes a changed audience and waits for another explicit confirmation', async () => {
      const next = { ...impact, token: 'impact-b', willBePublic: true }
      mocks.request
        .mockRejectedValueOnce(
          new GraphQLRequestError(new Response(), [{ extensions: { code: 4590 } }]),
        )
        .mockResolvedValueOnce({ docsImpact: next })
      const view = renderHook(() => usePublishQueue())
      await act(async () => view.result.current.release())
      await act(async () => view.result.current.confirmRelease())
      expect(mocks.request).toHaveBeenCalledTimes(3)
      expect(mocks.request).toHaveBeenLastCalledWith(
        S.docsImpact,
        { community: 'home', collectionId: 'collection-a' },
        { accountScope: 'user:owner' },
      )
      expect(view.result.current.pendingRelease).toMatchObject({ impact: next, refreshed: true })
      expect(mocks.reloadSideTree).not.toHaveBeenCalled()
      await act(async () => view.result.current.confirmRelease())
      expect(mocks.request).toHaveBeenLastCalledWith(
        S.releaseDocsQueue,
        expect.objectContaining({ impactToken: next.token }),
        { accountScope: 'user:owner' },
      )
    })

    it('invalidates confirmation when the queue revision changes', async () => {
      const view = renderHook(() => usePublishQueue())
      await act(async () => view.result.current.release())
      mocks.queue = { ...mocks.queue, revision: 5 }
      view.rerender()
      await act(async () => view.result.current.confirmRelease())
      expect(view.result.current.pendingRelease).toBeNull()
      expect(mocks.request).toHaveBeenCalledOnce()
    })

    it('does not retry a failed mutation or reuse its token', async () => {
      mocks.request.mockRejectedValueOnce(new Error('network unavailable'))
      const view = renderHook(() => usePublishQueue())
      await act(async () => view.result.current.release())
      await act(async () => view.result.current.confirmRelease())
      expect(mocks.request).toHaveBeenCalledTimes(2)
      expect(view.result.current.pendingRelease).toBeNull()
      expect(mocks.reloadSideTree).not.toHaveBeenCalled()
    })

    it('blocks publishing if the impact preview is unavailable', async () => {
      mocks.request.mockReset().mockResolvedValueOnce({ docsImpact: null })
      const view = renderHook(() => usePublishQueue())
      await act(async () => view.result.current.release())
      expect(mocks.request).toHaveBeenCalledOnce()
      expect(view.result.current.pendingRelease).toBeNull()
    })
  })

  it('does not release a queue that requires approval while it is pending', async () => {
    mocks.queue.approvalRequired = true
    mocks.queue.approvalStatus = 'PENDING'
    mocks.queue.articles = [{ articleId: 'doc', workingCopyId: 'copy', revision: 1, title: 'Doc' }]
    const view = renderHook(() => usePublishQueue())
    await act(async () => view.result.current.release())
    expect(mocks.request).not.toHaveBeenCalled()
  })

  it('does not enqueue unsaved edits', async () => {
    mocks.dirty = true
    const view = renderHook(() => usePublishQueue())
    await act(async () => view.result.current.enqueue())
    expect(mocks.request).not.toHaveBeenCalled()
  })

  it('requires field choices for a conflict and merges at the checked revisions', async () => {
    mocks.queue.articles = [{ articleId: 'doc', workingCopyId: 'copy', revision: 2, title: 'Doc' }]
    mocks.request
      .mockResolvedValueOnce({
        mergeDocsQueueCopy: {
          conflict: {
            fields: ['TITLE'],
            queueRevision: 4,
            defaultRevision: 7,
            workingCopyRevision: 2,
          },
        },
      })
      .mockResolvedValueOnce({ mergeDocsQueueCopy: { queueRevision: 5, conflict: null } })
    const view = renderHook(() => usePublishQueue())
    await act(async () => view.result.current.mergeDefault())
    expect(view.result.current.mergeConflict?.fields).toEqual(['TITLE'])
    await act(async () => view.result.current.mergeDefault([{ field: 'TITLE', side: 'SOURCE' }]))
    expect(mocks.request).toHaveBeenLastCalledWith(
      S.mergeDocsQueueCopy,
      expect.objectContaining({
        queueRevision: 4,
        defaultRevision: 7,
        workingCopyRevision: 2,
        choices: [{ field: 'TITLE', side: 'SOURCE' }],
      }),
    )
    expect(view.result.current.mergeConflict).toBeNull()
  })

  it('does not merge while the editor has unsaved changes', async () => {
    mocks.queue.articles = [{ articleId: 'doc', workingCopyId: 'copy', revision: 2, title: 'Doc' }]
    mocks.dirty = true
    const view = renderHook(() => usePublishQueue())
    await act(async () => view.result.current.mergeDefault())
    expect(mocks.request).not.toHaveBeenCalled()
  })

  it('discards conflict choices when the queue revision changed', async () => {
    mocks.queue.articles = [{ articleId: 'doc', workingCopyId: 'copy', revision: 2, title: 'Doc' }]
    mocks.request.mockResolvedValueOnce({
      mergeDocsQueueCopy: {
        conflict: {
          fields: ['TITLE'],
          queueRevision: 4,
          defaultRevision: 7,
          workingCopyRevision: 2,
        },
      },
    })
    const view = renderHook(() => usePublishQueue())
    await act(async () => view.result.current.mergeDefault())
    mocks.queue = { ...mocks.queue, revision: 5 }
    view.rerender()
    await act(async () => view.result.current.mergeDefault([{ field: 'TITLE', side: 'SOURCE' }]))
    expect(mocks.request).toHaveBeenCalledTimes(1)
    expect(view.result.current.mergeConflict).toBeNull()
  })

  it('does not reload over edits made while the queue is publishing', async () => {
    mocks.queue.articles = [{ articleId: 'doc', workingCopyId: 'copy', revision: 1, title: 'Doc' }]
    let finish: (() => void) | undefined
    mocks.request.mockResolvedValueOnce({ docsImpact: { ...impact, token: null } })
    mocks.request.mockReturnValueOnce(
      new Promise((resolve) => {
        finish = () => resolve({})
      }),
    )
    const view = renderHook(() => usePublishQueue())
    let publishing: Promise<void>
    act(() => {
      publishing = view.result.current.release()
    })
    await act(async () => {
      await Promise.resolve()
    })
    expect(mocks.request).toHaveBeenCalledTimes(2)
    mocks.dirty = true
    view.rerender()
    await act(async () => {
      finish?.()
      await publishing
    })
    expect(mocks.reloadDocDraft).not.toHaveBeenCalled()
  })

  it('requires explicit confirmation before discarding Queue-only edits', async () => {
    mocks.queue.articles = [{ articleId: 'doc', workingCopyId: 'copy', revision: 2, title: 'Doc' }]
    const proof = { formatVersion: 1, hash: 'confirmation-hash' }
    mocks.request.mockResolvedValueOnce({
      docsDequeuePreview: { requiresConfirmation: true, confirmation: proof },
    })
    const view = renderHook(() => usePublishQueue())
    await act(async () => view.result.current.prepareDequeue('doc'))
    expect(view.result.current.pendingDequeue).toMatchObject({
      articleId: 'doc',
      queueRevision: 4,
      confirmation: proof,
    })
    expect(mocks.request).toHaveBeenCalledTimes(1)
    await act(async () => view.result.current.confirmDequeue())
    expect(mocks.request).toHaveBeenLastCalledWith(
      S.dequeueDocs,
      expect.objectContaining({
        articleIds: ['doc'],
        queueRevision: 4,
        confirmation: proof,
      }),
    )
    expect(view.result.current.pendingDequeue).toBeNull()
  })
})
