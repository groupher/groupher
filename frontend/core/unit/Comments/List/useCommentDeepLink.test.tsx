import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { act, renderHook, waitFor } from '@testing-library/react'
import type { PropsWithChildren } from 'react'
import { expect, it, vi } from 'vitest'

import { browserGraphQLRequest } from '~/graphql/client'

import useCommentDeepLink from './useCommentDeepLink'

vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: vi.fn() }))
vi.mock('~/stores/account/hooks', () => ({
  default: () => ({ accountScope: null, loading: false }),
}))
vi.mock('../pagination/context', () => ({
  useCommentFeed: () => ({
    collection: { article: { community: 'home', innerId: '1', thread: 'POST' } },
  }),
}))

it('shows the readable reply while folded and scrolls to the reply when its branch mounts', async () => {
  const root = document.createElement('div')
  document.body.append(root)
  window.history.replaceState(null, '', '#comment-22')
  const client = new QueryClient()
  const wrapper = ({ children }: PropsWithChildren) => (
    <QueryClientProvider client={client}>{children}</QueryClientProvider>
  )
  vi.mocked(browserGraphQLRequest).mockResolvedValue({ oneComment: { innerId: '22' } })
  const ref = { current: root }
  const hook = renderHook(() => useCommentDeepLink(ref), { wrapper })
  try {
    await waitFor(() => expect(hook.result.current?.innerId).toBe('22'))
    const reply = document.createElement('div')
    reply.id = 'comment-22'
    reply.scrollIntoView = vi.fn()
    root.append(reply)
    await waitFor(() => expect(hook.result.current).toBeNull())
    await waitFor(() => expect(reply.scrollIntoView).toHaveBeenCalledWith({ block: 'center' }))
  } finally {
    hook.unmount()
    client.clear()
    root.remove()
    window.history.replaceState(null, '', '/')
  }
})

it('clears the previous reply when the next fragment targets an unreadable reply', async () => {
  const root = document.createElement('div')
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const wrapper = ({ children }: PropsWithChildren) => (
    <QueryClientProvider client={client}>{children}</QueryClientProvider>
  )
  window.history.replaceState(null, '', '#comment-22')
  vi.mocked(browserGraphQLRequest)
    .mockResolvedValueOnce({ oneComment: { innerId: '22' } })
    .mockResolvedValueOnce({ oneComment: null })
  const ref = { current: root }
  const hook = renderHook(() => useCommentDeepLink(ref), { wrapper })
  try {
    await waitFor(() => expect(hook.result.current?.innerId).toBe('22'))
    act(() => {
      window.history.replaceState(null, '', '#comment-23')
      window.dispatchEvent(new HashChangeEvent('hashchange'))
    })
    await waitFor(() => expect(client.isFetching()).toBe(0))
    expect(hook.result.current).toBeNull()
    expect(vi.mocked(browserGraphQLRequest).mock.lastCall?.[1]).toMatchObject({
      comment: { innerId: '23' },
    })
  } finally {
    hook.unmount()
    client.clear()
    window.history.replaceState(null, '', '/')
  }
})
