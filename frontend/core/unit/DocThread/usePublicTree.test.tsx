import { QueryClientProvider, dehydrate, focusManager } from '@tanstack/react-query'
import { act, render, screen, waitFor } from '@testing-library/react'
import { renderToString } from 'react-dom/server'
import { expect, it, vi } from 'vitest'

import ArticleQueryProvider, { useArticleQueryContext } from '~/query/ArticleQueryProvider'
import { createQueryClient } from '~/query/queryClient'
import type { TArticle, TDocPublicTree } from '~/spec'

import Header from './Article/Header'
import usePublicTree from './usePublicTree'

const state = vi.hoisted(() => ({
  accountScope: 'user:alice' as string | null,
  revision: 'first',
  allowed: true,
  request: vi.fn(),
}))

vi.mock('./Article/Header/Topping', () => ({ default: () => null }))
vi.mock('./Article/Header/salon', () => ({ default: () => ({}) }))
vi.mock('~/stores/account/hooks', () => ({ default: () => state }))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ slug: 'home' }) }))
vi.mock('./collection', () => ({ useDocCollection: () => ({ selected: { id: 'docs-id' } }) }))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: state.request }))
vi.mock('~/hooks/useArticleState', () => ({
  default: (content: unknown) => (content ? { content } : null),
}))

function Reader({ initialTree }: { initialTree?: TDocPublicTree }) {
  const tree = usePublicTree(initialTree)
  const article = useArticleQueryContext()?.article
  return (
    <output>
      {tree.tabs[0]?.id ?? 'empty'} / {article?.title ?? 'empty'}
    </output>
  )
}

it('isolates Docs content across accounts and rechecks on entry and revocation', async () => {
  const client = createQueryClient()
  state.request.mockImplementation(async (_document, _vars, options) => {
    if (!state.allowed) throw new Error('denied')
    const owner = options.accountScope ?? (options.publicOnly ? 'public' : 'unsafe')
    const value = owner + ':' + state.revision
    return { doc: { title: value }, docPublicTree: { tabs: [{ id: value }] } }
  })
  const view = () => (
    <QueryClientProvider client={client}>
      <ArticleQueryProvider
        community='home'
        thread='DOC'
        innerId='23'
        accountScope={state.accountScope ?? undefined}
      >
        <Reader />
      </ArticleQueryProvider>
    </QueryClientProvider>
  )
  const check = async (value: string) => {
    await screen.findByText(value + ' / ' + value)
  }
  const first = render(view())
  await check('user:alice:first')
  expect(dehydrate(client).queries).toEqual([])
  expect(
    client
      .getQueryCache()
      .getAll()
      .every((q) => q.queryKey[1] === 'user:alice'),
  ).toBe(true)
  state.accountScope = 'user:bob'
  first.rerender(view())
  expect(screen.queryByText(/user:alice/)).toBeNull()
  await check('user:bob:first')
  first.unmount()
  state.revision = 'next'
  const second = render(view())
  await check('user:bob:next')
  let release!: () => void
  const slow = new Promise<void>((resolve) => {
    release = resolve
  })
  const refresh = async () => {
    await slow
    return {
      doc: { title: 'user:bob:updated' },
      docPublicTree: { tabs: [{ id: 'user:bob:updated' }] },
    }
  }
  state.request.mockImplementationOnce(refresh).mockImplementationOnce(refresh)
  const beforeRefresh = state.request.mock.calls.length
  try {
    act(() => {
      focusManager.setFocused(false)
      focusManager.setFocused(true)
    })
    await waitFor(() => expect(state.request).toHaveBeenCalledTimes(beforeRefresh + 2))
    expect(screen.getByText('user:bob:next / user:bob:next')).toBeTruthy()
    release()
    await check('user:bob:updated')
  } finally {
    release()
    focusManager.setFocused(undefined)
  }
  state.allowed = false
  try {
    act(() => {
      focusManager.setFocused(false)
      focusManager.setFocused(true)
    })
    await waitFor(() => expect(screen.getByText('empty / empty')).toBeTruthy())
  } finally {
    focusManager.setFocused(undefined)
  }
  state.allowed = true
  state.accountScope = null
  second.rerender(view())
  await check('public:next')
  expect(state.request.mock.calls.slice(-2).every(([, , opts]) => opts.publicOnly)).toBe(true)
  second.unmount()
  client.clear()
})

it('renders the SSR seed without serializing member content to public query hydration', () => {
  state.accountScope = 'user:member'
  const client = createQueryClient()
  const html = renderToString(
    <QueryClientProvider client={client}>
      <ArticleQueryProvider
        community='home'
        thread='DOC'
        innerId='23'
        accountScope='user:member'
        initialArticle={{ title: 'member-doc' } as TArticle}
      >
        <Reader
          initialTree={{ tabs: [{ id: 'member-tree', type: 'TAB', groups: [], pins: [] }] }}
        />
      </ArticleQueryProvider>
    </QueryClientProvider>,
  )
  expect(html).toContain('member-doc')
  expect(html).toContain('member-tree')
  expect(dehydrate(client).queries).toEqual([])
  client.clear()
})

it('does not report a missing document until the first read has settled', async () => {
  const client = createQueryClient()
  let resolve!: (value: { doc: null }) => void
  state.request.mockImplementationOnce(
    () =>
      new Promise((done) => {
        resolve = done
      }),
  )
  const view = render(
    <QueryClientProvider client={client}>
      <ArticleQueryProvider community='home' thread='DOC' innerId='23' accountScope='user:member'>
        <Header tree={{ tabs: [] }} />
      </ArticleQueryProvider>
    </QueryClientProvider>,
  )
  expect(screen.queryByText('Doc not found')).toBeNull()
  await act(async () => resolve({ doc: null }))
  await screen.findByText('Doc not found')
  view.unmount()
  client.clear()
})
