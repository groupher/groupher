import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { renderHook, waitFor } from '@testing-library/react'
import type { PropsWithChildren } from 'react'
import { expect, it, vi } from 'vitest'

import type { TCommentPage } from '~/query/commentPage'

import useCommentPages from './usePages'
const { batch } = vi.hoisted(() => ({ batch: vi.fn(async (_ids: string[]) => ({})) }))
vi.mock('~/query', () => ({
  Q: {
    viewer: {
      commentStates: (account: string, _article: unknown, ids: string[]) => ({
        queryKey: ['viewer', account, ids],
        queryFn: () => batch(ids),
        staleTime: Infinity,
      }),
    },
  },
}))
vi.mock('~/stores/account/hooks', () => ({
  default: () => ({ accountScope: 'alice', user: null }),
}))
vi.mock('~/hooks/useViewingArticle', () => ({ default: () => ({ stats: {} }) }))
const collection = {
  article: { community: 'home', thread: 'POST' as const, innerId: '1' },
  mode: 'REPLIES' as const,
}
const page = (innerId: string) =>
  ({
    entries: [{ innerId }],
    pinnedEntries: [],
    pageInfo: {
      api: 'cursor',
      __typename: 'CursorPageInfo',
      startCursor: null,
      endCursor: null,
      hasNextPage: false,
      hasPreviousPage: false,
    },
  }) as TCommentPage
it('appending a cursor chunk fetches viewer state only for the new chunk', async () => {
  batch.mockClear()
  const client = new QueryClient()
  const wrapper = ({ children }: PropsWithChildren) => (
    <QueryClientProvider client={client}>{children}</QueryClientProvider>
  )
  const first = page('1'),
    second = page('2')
  const { rerender } = renderHook(({ pages }) => useCommentPages(pages, collection), {
    wrapper,
    initialProps: { pages: [first] },
  })
  await waitFor(() => expect(batch).toHaveBeenCalledTimes(1))
  rerender({ pages: [first, second] })
  await waitFor(() => expect(batch).toHaveBeenCalledTimes(2))
  expect(batch.mock.calls.map(([ids]) => ids)).toEqual([['1'], ['2']])
})

it('keeps pinned entries, references and replies in their original viewer page', async () => {
  batch.mockClear()
  const client = new QueryClient()
  const wrapper = ({ children }: PropsWithChildren) => (
    <QueryClientProvider client={client}>{children}</QueryClientProvider>
  )
  const first = page('1')
  first.pinnedEntries = [{ innerId: '9' }] as TCommentPage['entries']
  first.entries[0] = {
    ...first.entries[0],
    replyToComment: { innerId: '7' },
    replies: [{ innerId: '8', replyToComment: { innerId: '7' } }],
  } as TCommentPage['entries'][number]
  const next = page('2')
  next.pinnedEntries = first.pinnedEntries
  const { result, rerender } = renderHook(({ pages }) => useCommentPages(pages, collection), {
    wrapper,
    initialProps: { pages: [first] },
  })
  await waitFor(() => expect(batch).toHaveBeenCalledTimes(1))
  expect(batch.mock.calls[0][0].toSorted()).toEqual(['1', '7', '8', '9'])
  rerender({ pages: [first, next] })
  await waitFor(() => expect(batch).toHaveBeenCalledTimes(2))
  expect(batch.mock.calls[1][0].toSorted()).toEqual(['2', '9'])
  expect(result.current[0].entries[0].replies?.[0].replyToComment?.innerId).toBe('7')
  expect(result.current[1].pinnedEntries).toEqual([])
  client.clear()
})
