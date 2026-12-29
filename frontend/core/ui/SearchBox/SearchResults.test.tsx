import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { fireEvent, render, screen } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'

import SearchResults from './SearchResults'

const { request } = vi.hoisted(() => ({ request: vi.fn() }))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: request }))
vi.mock('./salon/search_results', () => ({ default: () => ({}) }))
vi.mock('~/platform/Link', () => ({
  default: ({ href, children }: { href: string; children: React.ReactNode }) => (
    <a href={href}>{children}</a>
  ),
}))

describe('community article search', () => {
  it.each([
    ['DOC', '/xx/doc/42/doc'],
    ['BLOG', '/xx/blog/42'],
    ['CHANGELOG', '/xx/changelog/42'],
  ])('links %s results to their detail route', async (thread, href) => {
    const client = new QueryClient()
    request.mockResolvedValueOnce({
      searchOwnedArticles: {
        entries: [
          {
            id: 'article-id',
            title: 'Docker',
            digest: 'Published',
            upvotesCount: 0,
            commentsCount: 0,
            path: { community: 'xx', thread, innerId: '42' },
          },
        ],
        endCursor: null,
        hasNextPage: false,
      },
    })

    render(
      <QueryClientProvider client={client}>
        <SearchResults community='xx' accountScope='user:reader' onClose={vi.fn()} />
      </QueryClientProvider>,
    )
    fireEvent.change(screen.getByRole('combobox'), { target: { value: thread } })
    fireEvent.change(screen.getByRole('searchbox'), { target: { value: 'Docker' } })
    fireEvent.click(screen.getByRole('button', { name: '搜索' }))
    expect(await screen.findByRole('link')).toHaveAttribute('href', href)
    client.clear()
  })

  it('uses the current binding and clears the previous page if authorization expires', async () => {
    const client = new QueryClient()
    request
      .mockResolvedValueOnce({
        searchOwnedArticles: {
          entries: [
            {
              id: 'article-id',
              title: 'Docker',
              digest: 'Published',
              upvotesCount: 5,
              commentsCount: 2,
              path: { community: 'xx', thread: 'POST', innerId: '37' },
            },
          ],
          endCursor: 'next-page',
          hasNextPage: true,
        },
      })
      .mockRejectedValueOnce(new Error('SEARCH_UNAVAILABLE'))

    render(
      <QueryClientProvider client={client}>
        <SearchResults community='xx' accountScope='user:reader' onClose={vi.fn()} />
      </QueryClientProvider>,
    )
    fireEvent.change(screen.getByRole('searchbox'), { target: { value: ' Docker ' } })
    fireEvent.click(screen.getByRole('button', { name: '搜索' }))
    const result = await screen.findByRole('link')
    expect(result).toHaveAttribute('href', '/xx/post/37')
    expect(result).toHaveTextContent('5 票 · 2 条评论')
    expect(request.mock.calls[0][1]).toEqual({
      communityRef: 'xx',
      thread: 'POST',
      text: 'Docker',
      pagi: { cursor: { first: 20, after: null } },
    })
    expect(request.mock.calls[0][2].accountScope).toBe('user:reader')
    fireEvent.click(screen.getByRole('button', { name: '加载更多' }))
    await screen.findByText('搜索暂不可用，请重新搜索')
    expect(request.mock.calls[1][1].pagi.cursor.after).toBe('next-page')
    expect(screen.queryByRole('link')).toBeNull()
    client.clear()
  })
})
