import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { render, screen } from '@testing-library/react'

import ReviewNotice from './ReviewNotice'

const { request, useAccount } = vi.hoisted(() => ({ request: vi.fn(), useAccount: vi.fn() }))
const target = { type: 'ARTICLE', articleId: 'article-1' } as const

vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: request }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/stores/account/hooks', () => ({ default: useAccount }))

beforeEach(() => {
  request.mockReset()
  request.mockResolvedValue({
    artimentReviewNotice: { status: 'waiting_human', failureCode: null },
  })
})

it.each([
  { viewer: null, author: 'author' },
  { viewer: 'member', author: 'author' },
  { viewer: 'member', author: undefined },
])('skips the review request for viewer $viewer and author $author', ({ viewer, author }) => {
  useAccount.mockReturnValue({
    accountScope: viewer ? `user:${viewer}` : null,
    user: viewer ? { login: viewer } : null,
  })

  render(
    <QueryClientProvider client={new QueryClient()}>
      <ReviewNotice target={target} authorLogin={author} />
    </QueryClientProvider>,
  )

  expect(request).not.toHaveBeenCalled()
  expect(screen.queryByRole('status')).not.toBeInTheDocument()
})

it('shows the author-safe status without requesting reviewer evidence', async () => {
  useAccount.mockReturnValue({ accountScope: 'user:author', user: { login: 'author' } })

  render(
    <QueryClientProvider client={new QueryClient()}>
      <ReviewNotice target={target} authorLogin='author' />
    </QueryClientProvider>,
  )

  expect(await screen.findByText('content_review.status.waiting_human')).toBeInTheDocument()
  expect(request.mock.calls[0][1]).toEqual({
    target: { type: 'ARTICLE', articleId: 'article-1' },
  })
})
