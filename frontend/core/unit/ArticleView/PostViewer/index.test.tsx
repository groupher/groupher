import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { render, screen } from '@testing-library/react'
import { expect, it, vi } from 'vitest'

import PostViewer from '.'

const state = vi.hoisted(() => ({
  article: {
    innerId: '1',
    title: 'Discussion',
    community: { slug: 'home' },
    meta: { thread: 'POST' },
  },
  request: vi.fn(),
}))
vi.mock('~/stores/article/hooks', () => ({ default: () => ({ article: state.article }) }))
vi.mock('~/stores/community/hooks', () => ({
  default: () => ({ slug: 'home', subscriptionChoicesEnabled: true }),
}))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'user:member' }) }))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: state.request }))
vi.mock('~/query', () => ({
  Q: { ticket: { postProgress: () => ({ queryKey: ['progress'], queryFn: () => [] }) } },
}))
vi.mock('~/hooks/useBroadcast', () => ({ default: () => ({}) }))
vi.mock('./salon', () => ({ default: () => ({}), cn: () => '' }))
vi.mock('./ArticleInfo', () => ({ default: () => null }))
vi.mock('./Header', () => ({ default: () => null }))
vi.mock('./FixedHeader', () => ({ default: () => null }))
vi.mock('../ArticleBroadcast', () => ({ default: () => null }))
vi.mock('../ArticleFooter', () => ({ default: () => null }))
vi.mock('~/render/ArtimentBody', () => ({ default: () => null }))
vi.mock('~/ui/Loading', () => ({ ArticleContentLoading: () => null }))
vi.mock('~/ui/GotoTop', () => ({ default: () => null }))
vi.mock('~/ui/ViewportTracker', () => ({ default: () => null }))
vi.mock('~/unit/AlertWall/ReportAction', () => ({ default: () => null }))
vi.mock('~/unit/AlertWall/ReviewNotice', () => ({ default: () => null }))
vi.mock('~/unit/PostTicketProgress', () => ({ default: () => null }))
vi.mock('~/ui/Buttons/Button', () => ({ default: 'button' }))

it('按 PostDetailFields 的 meta.thread 展示本人订阅操作', async () => {
  state.request.mockResolvedValue({ postSubscriptionChoice: { scopeRef: '19', current: null } })
  render(
    <QueryClientProvider client={new QueryClient()}>
      <PostViewer />
    </QueryClientProvider>,
  )
  expect(await screen.findByRole('region', { name: '帖子订阅' })).toBeVisible()
  expect(await screen.findByText('新评论 · 站内通知')).toBeVisible()
  expect(screen.getAllByRole('button', { name: '订阅' })).toHaveLength(3)
  expect(state.request).toHaveBeenCalledWith(
    expect.anything(),
    { article: { community: 'home', innerId: 1, thread: 'POST' }, option: 'POST_COMMENT' },
    expect.objectContaining({ accountScope: 'user:member' }),
  )
})
