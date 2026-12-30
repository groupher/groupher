import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import { getOperationAST, type DocumentNode } from 'graphql'
import type { ComponentType, ReactNode } from 'react'
import { beforeEach, expect, it, vi } from 'vitest'

import { Route as Doc } from './doc/$id/$slug'
import { Route as Ticket } from './ticket/$id'

const state = vi.hoisted(() => ({
  request: vi.fn(),
  restricted: false,
  accountScope: 'user:member',
  ticket: { innerId: 23, title: 'Ticket', feedbackSummary: {}, updates: [], sources: [] },
}))

vi.mock('@tanstack/react-router', () => ({
  createFileRoute: () => (options: unknown) => ({
    options,
    useParams: () => ({ community: 'home', id: '23', slug: 'guide' }),
    useRouteContext: () => ({ docPublicTree: { tabs: [] } }),
    useLoaderData: () => ({
      restricted: state.restricted ? { title: 'Restricted' } : null,
      ticket: state.restricted ? null : state.ticket,
    }),
  }),
}))
vi.mock('@community/query/queries', () => ({
  communityQueries: {
    ticket: (_community: string, _id: number, scope: string) => ({
      queryKey: ['ticket', scope],
      queryFn: () => state.ticket,
    }),
  },
}))
vi.mock('@community/query/restrictedResource', () => ({}))
vi.mock('@community/server/public-path', () => ({}))
vi.mock('@community/components/RestrictedResource', () => ({ default: () => 'Restricted' }))
vi.mock('~/query/ArticleQueryProvider', () => ({
  default: ({ children }: { children: ReactNode }) => children,
}))
vi.mock('~/unit/DocThread', () => ({ default: () => null }))
vi.mock('~/unit/ArticleView/ArticleFooter', () => ({ default: () => null }))
vi.mock('~/unit/KanbanThread/Feedback/Summary', () => ({ default: () => null }))
vi.mock('~/unit/MentionsGraph', () => ({ default: () => null }))
vi.mock('~/platform', () => ({ Link: 'a' }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: state.accountScope }) }))
vi.mock('~/stores/community/hooks', () => ({
  default: () => ({ slug: 'home', subscriptionChoicesEnabled: true }),
}))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: state.request }))
vi.mock('~/ui/Buttons/Button', () => ({
  default: ({
    children,
    onClick,
    disabled,
  }: {
    children: ReactNode
    onClick: () => void
    disabled: boolean
  }) => (
    <button type='button' onClick={onClick} disabled={disabled}>
      {children}
    </button>
  ),
}))

const resources = [
  {
    route: Doc,
    label: '文档发布',
    query: 'PostSubscriptionChoice',
    mutation: 'UpdatePostSubscription',
    path: { article: { community: 'home', innerId: 23, thread: 'DOC' }, option: 'DOC_RELEASE' },
  },
  {
    route: Ticket,
    label: '工单进展',
    query: 'TicketSubscriptionChoice',
    mutation: 'UpdateTicketSubscription',
    path: { community: 'home', innerId: 23 },
  },
]

beforeEach(() => {
  state.restricted = false
  state.accountScope = 'user:member'
  state.request.mockReset()
})

function renderRoute(route: typeof Doc | typeof Ticket) {
  const Page = route.options.component as ComponentType
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  render(
    <QueryClientProvider client={client}>
      <Page />
    </QueryClientProvider>,
  )
  return client
}

it.each(resources)(
  '$label 使用详情页路径提交订阅并回读本人选择',
  async ({ route, label, query, mutation, path }) => {
    let current: {
      subscriptionId: string
      revision: number
      paused: boolean
      emailEnabled: boolean
    } | null = null
    state.request.mockImplementation(async (document: DocumentNode) => {
      const name = getOperationAST(document)?.name?.value
      if (name === query) {
        return { [query[0].toLowerCase() + query.slice(1)]: { scopeRef: '19', current } }
      }
      expect(name).toBe(mutation)
      current = { subscriptionId: '31', revision: 1, paused: false, emailEnabled: false }
      return { [mutation[0].toLowerCase() + mutation.slice(1)]: { current } }
    })
    renderRoute(route)
    expect(await screen.findByText(label + ' · 站内通知')).toBeTruthy()
    fireEvent.click(screen.getByRole('button', { name: '订阅' }))
    await screen.findByRole('button', { name: '取消订阅' })
    expect(state.request.mock.calls.map(([, variables]) => variables)).toEqual([
      path,
      {
        ...path,
        scopeRef: '19',
        subscriptionId: '0',
        revision: 0,
        action: 'SELECT',
        commandId: expect.any(String),
      },
      path,
    ])
    for (const [, , options] of state.request.mock.calls) {
      expect(options.accountScope).toBe('user:member')
    }
  },
)

it.each(resources)('$label 受限详情不读取订阅', ({ route }) => {
  state.restricted = true
  renderRoute(route)
  expect(screen.getByText('Restricted')).toBeTruthy()
  expect(state.request).not.toHaveBeenCalled()
})

it.each(resources)('$label 未获公开绑定时不提供订阅操作', async ({ route, query }) => {
  state.request.mockResolvedValue({ [query[0].toLowerCase() + query.slice(1)]: null })
  const client = renderRoute(route)
  await waitFor(() => expect(client.isFetching()).toBe(0))
  expect(state.request).toHaveBeenCalledTimes(1)
  expect(screen.queryByRole('button', { name: '订阅' })).toBeNull()
})

it.each(resources)('$label 授权复核失败时拒绝操作', async ({ route }) => {
  state.request.mockRejectedValue(new Error('resource_unverified'))
  renderRoute(route)
  expect((await screen.findByRole('alert')).textContent).toBe('暂时无法读取订阅')
  expect(screen.queryByRole('button', { name: '订阅' })).toBeNull()
})

it('切号时不回显旧工单及旧订阅，重授后仅显示新选择', async () => {
  const Page = Ticket.options.component as ComponentType
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const page = () => (
    <QueryClientProvider client={client}>
      <Page />
    </QueryClientProvider>
  )
  state.request.mockResolvedValue({
    ticketSubscriptionChoice: {
      scopeRef: '19',
      current: { subscriptionId: '31', revision: 1, paused: false, emailEnabled: true },
    },
  })
  const view = render(page())
  await screen.findByText('关闭邮件提醒')
  state.accountScope = 'user:other'
  state.request.mockResolvedValue({ ticketSubscriptionChoice: null })
  view.rerender(page())
  expect(screen.queryByText('Ticket')).toBeNull()
  expect(screen.queryByText('关闭邮件提醒')).toBeNull()
  await waitFor(() => expect(client.isFetching()).toBe(0))
  expect(screen.queryByText('取消订阅')).toBeNull()
  state.accountScope = 'user:member'
  state.request.mockResolvedValue({ ticketSubscriptionChoice: { scopeRef: '19', current: null } })
  view.rerender(page())
  await screen.findByText('订阅')
  expect(screen.queryByText('关闭邮件提醒')).toBeNull()
})
