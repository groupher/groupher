import 'fake-indexeddb/auto'
import { GROUPHER_AUTH_SIGNED_IN_COOKIE } from '@groupher/contracts/auth'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { act, renderHook, waitFor } from '@testing-library/react'
import type { ReactNode } from 'react'

import { inboxOperationKey } from '~/query/inboxOperation'
import { commentKeys, viewerQueryKeys } from '~/query/key'
import { cmdIntentRepository, createCmdIntent } from '~/query/mutation/cmdIntent'
import useCmdIntentRecovery from '~/query/useCmdIntentRecovery'
import type { TArticle, TUser } from '~/spec'

import useAccount from './hooks'
import Provider from './provider'

const sessionUser: TUser = {
  avatar: 'https://static.groupher.com/icons/cmd/alien_user3.svg',
  login: 'e2e',
  nickname: 'E2E User',
}

const wrapperFor = (queryClient: QueryClient, user: TUser | null = null) => {
  return ({ children }: { children: ReactNode }) => (
    <QueryClientProvider client={queryClient}>
      <Provider initData={{ loading: false, user }}>{children}</Provider>
    </QueryClientProvider>
  )
}

describe('stores/account/provider', () => {
  beforeEach(() => {
    document.cookie = `${GROUPHER_AUTH_SIGNED_IN_COOKIE}=1; Path=/`
  })

  afterEach(() => {
    document.cookie = `${GROUPHER_AUTH_SIGNED_IN_COOKIE}=; Max-Age=0; Path=/`
    vi.unstubAllGlobals()
  })

  it('probes the real session query after hydration when the signed-in hint has an anonymous seed', async () => {
    const request = vi.fn().mockResolvedValue(
      Response.json({
        data: { sessionState: { isValid: true, user: sessionUser } },
      }),
    )
    vi.stubGlobal('fetch', request)
    const queryClient = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    })

    const { result, rerender } = renderHook(() => useAccount(), {
      wrapper: wrapperFor(queryClient),
    })

    await waitFor(() => expect(request).toHaveBeenCalledOnce())
    await waitFor(() => {
      expect(result.current.loading).toBe(false)
      expect(result.current.user?.login).toBe('e2e')
    })
    rerender()
    expect(result.current.isLogin).toBe(true)
    expect(result.current.user?.login).toBe('e2e')
  })

  it('keeps a resolved SSR user without probing again', async () => {
    const request = vi.fn()
    vi.stubGlobal('fetch', request)
    const queryClient = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    })

    const { result } = renderHook(() => useAccount(), {
      wrapper: wrapperFor(queryClient, sessionUser),
    })

    await waitFor(() => expect(result.current.user?.login).toBe('e2e'))
    expect(request).not.toHaveBeenCalled()
  })

  it('clears private query data when the session changes accounts', async () => {
    const queryClient = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    })
    const oldKey = viewerQueryKeys.myReports('user:e2e', 1)
    const inbox = [...viewerQueryKeys.all, 'user:e2e', 'inbox', 'MENTION', 20]
    const privateStats = ['article', 'article-stats', 'home', 'POST', '42', 'user:e2e']
    queryClient.setQueryData(privateStats, { views: 8 })
    const previous = inboxOperationKey('user:e2e', 'MENTION')
    const next = inboxOperationKey('user:another', 'MENTION')
    sessionStorage.setItem(previous, 'old-operation')
    sessionStorage.setItem(next, 'new-operation')
    queryClient.setQueryData(inbox, { entries: ['private'] })
    queryClient.setQueryData(oldKey, { entries: ['private'] })
    const privateTicket = ['ticket', 'internal-detail', 'home', 'uuid']
    const privateBoard = ['ticket', 'kanban', 'internal', 'home', 20, {}]
    const publicBoard = ['ticket', 'feedback', 'home', 'board']
    for (const key of [privateTicket, privateBoard, publicBoard])
      queryClient.setQueryData(key, { ticketsCount: 1 })

    const { result } = renderHook(() => useAccount(), {
      wrapper: wrapperFor(queryClient, sessionUser),
    })
    expect(result.current.accountScope).toBe('user:e2e')

    act(() => {
      queryClient.setQueryData(viewerQueryKeys.session(), {
        sessionState: { isValid: true, user: { ...sessionUser, login: 'another' } },
      })
    })

    await waitFor(() => expect(result.current.accountScope).toBe('user:another'))
    await waitFor(() => expect(queryClient.getQueryData(oldKey)).toBeUndefined())
    expect(queryClient.getQueryData(inbox)).toBeUndefined()
    expect(queryClient.getQueryData(privateStats)).toBeUndefined()
    expect(sessionStorage.getItem(previous)).toBeNull()
    expect(sessionStorage.getItem(next)).toBe('new-operation')
    act(() => {
      queryClient.setQueryData(viewerQueryKeys.session(), {
        sessionState: { isValid: false, user: null },
      })
    })
    await waitFor(() => expect(result.current.isLogin).toBe(false))
    await waitFor(() => expect(sessionStorage.getItem(next)).toBeNull())
    expect(queryClient.getQueryData(privateTicket)).toBeUndefined()
    expect(queryClient.getQueryData(privateBoard)).toBeUndefined()
    expect(queryClient.getQueryData(publicBoard)).toEqual({ ticketsCount: 1 })
  })

  it('hides pending comments across accounts and restores the original intent on return', async () => {
    const queryClient = new QueryClient()
    const article = { community: { slug: 'c' }, thread: 'POST', innerId: '1' } as TArticle
    const commentKey = commentKeys.list('c', 'POST', '1')
    const publicRow = { innerId: '2' }
    queryClient.setQueryData(commentKey, { entries: [publicRow] })

    const intent = (await createCmdIntent({
      accountScope: 'user:e2e',
      operation: 'comment.create',
      targetKey: 'c:POST:1',
      target: {
        scope: { community: 'c', thread: 'POST', articleInnerId: '1' },
        articleKey: 'c:POST:1',
      },
      input: 'Unsent text from A',
    }))!
    const { result } = renderHook(
      () => ({
        scope: useAccount().accountScope,
        recovery: useCmdIntentRecovery(article),
      }),
      { wrapper: wrapperFor(queryClient, sessionUser) },
    )

    const containsPending = () =>
      JSON.stringify(queryClient.getQueryData(commentKey)).includes('Unsent text from A')
    await waitFor(() => expect(containsPending()).toBe(true))
    expect(result.current.recovery.pending[0]?.commandId).toBe(intent.commandId)

    const lateRead = Promise.withResolvers<typeof intent>()
    const get = vi.spyOn(cmdIntentRepository, 'get').mockReturnValueOnce(lateRead.promise)
    const switchAccount = (login: string) => {
      queryClient.setQueryData(viewerQueryKeys.session(), {
        sessionState: { isValid: true, user: { ...sessionUser, login } },
      })
    }
    try {
      act(() =>
        queryClient.setQueryData(commentKey, (page: object) => ({ ...page, pageNumber: 1 })),
      )
      expect(get).toHaveBeenCalled()
      act(() => switchAccount('another'))
      await waitFor(() => expect(result.current.scope).toBe('user:another'))
      await act(async () => lateRead.resolve(intent))

      expect(result.current.recovery.pending).toEqual([])
      expect(queryClient.getQueryData(commentKey)).toMatchObject({ entries: [publicRow] })
      expect(await cmdIntentRepository.get(intent.commandId)).toMatchObject({
        accountScope: 'user:e2e',
        input: 'Unsent text from A',
      })

      act(() => switchAccount('e2e'))
      await waitFor(() => expect(containsPending()).toBe(true))
      expect(result.current.recovery.pending[0]?.commandId).toBe(intent.commandId)
    } finally {
      get.mockRestore()
      await cmdIntentRepository.remove(intent.commandId)
    }
  })

  it('refreshes the canonical session profile', async () => {
    const refreshedUser = {
      ...sessionUser,
      nickname: 'Updated profile',
    }
    const request = vi
      .fn()
      .mockResolvedValue(
        Response.json({ data: { sessionState: { isValid: true, user: refreshedUser } } }),
      )
    vi.stubGlobal('fetch', request)
    const queryClient = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    })
    const { result } = renderHook(() => useAccount(), {
      wrapper: wrapperFor(queryClient, sessionUser),
    })

    await act(() => result.current.refreshSession())

    await waitFor(() => expect(result.current.user?.nickname).toEqual(refreshedUser.nickname))
    expect(request).toHaveBeenCalledOnce()
  })

  it('keeps an anonymous browser request-free when the signed-in hint is absent', async () => {
    document.cookie = `${GROUPHER_AUTH_SIGNED_IN_COOKIE}=; Max-Age=0; Path=/`
    const request = vi.fn()
    vi.stubGlobal('fetch', request)
    const queryClient = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    })

    const { result } = renderHook(() => useAccount(), {
      wrapper: wrapperFor(queryClient),
    })

    await waitFor(() => expect(result.current.loading).toBe(false))
    expect(result.current.isLogin).toBe(false)
    expect(request).not.toHaveBeenCalled()
  })
})
