import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import type { ReactNode } from 'react'

import CommunitySubscription from '.'
import PostSubscription from './PostSubscription'

const state = vi.hoisted(() => ({ request: vi.fn(), accountScope: 'a', enabled: true }))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: state.request }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: state.accountScope }) }))
vi.mock('~/stores/community/hooks', () => ({
  default: () => ({ slug: 'home', title: 'Home', subscriptionChoicesEnabled: state.enabled }),
}))
vi.mock('~/ui/Modal', () => ({ default: ({ children }: { children: ReactNode }) => children }))
vi.mock('~/ui/Buttons/Button', () => ({
  default: ({
    children,
    onClick,
    disabled,
  }: {
    children: ReactNode
    onClick: () => void
    disabled?: boolean
  }) => (
    <button type='button' onClick={onClick} disabled={disabled}>
      {children}
    </button>
  ),
}))
vi.mock('~/hooks/useTwBelt', () => ({ default: () => ({ cn: () => '', fg: () => '' }) }))

const renderPanel = () => {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const panel = () => (
    <QueryClientProvider client={client}>
      <CommunitySubscription />
    </QueryClientProvider>
  )
  const view = render(panel())
  return () => view.rerender(panel())
}

beforeEach(() => {
  state.accountScope = 'a'
  state.enabled = true
  state.request.mockReset()
})

test('环境关闭时不读取任何本人选择', () => {
  state.enabled = false
  renderPanel()
  expect(screen.queryByText('订阅社区')).toBeNull()
  expect(state.request).not.toHaveBeenCalled()
})

test('关闭入口与退出登录时隐藏选择，切换账号不继承原选择和对话框', async () => {
  state.request.mockImplementation(async (_document, _variables, { accountScope }) => ({
    communitySubscriptionChoice:
      accountScope === 'c'
        ? null
        : {
            postAvailable: true,
            current:
              accountScope === 'a' ? { subscriptionId: '8', revision: 1, paused: false } : null,
          },
  }))
  const rerender = renderPanel()
  fireEvent.click(await screen.findByText('管理订阅'))
  expect(await screen.findByRole('checkbox')).toBeChecked()
  state.accountScope = 'b'
  rerender()
  expect(await screen.findByText('订阅社区')).toBeVisible()
  expect(screen.queryByRole('checkbox')).toBeNull()
  state.accountScope = ''
  rerender()
  expect(screen.queryByText('订阅社区')).toBeNull()
  state.accountScope = 'c'
  rerender()
  await waitFor(() =>
    expect(state.request).toHaveBeenCalledWith(
      expect.anything(),
      { community: 'home' },
      expect.objectContaining({ accountScope: 'c' }),
    ),
  )
  expect(screen.queryByText('订阅社区')).toBeNull()
})

test('显式选择、确认失败重试、暂停恢复和取消均按当前修订提交', async () => {
  let current: { subscriptionId: string; revision: number; paused: boolean } | null = null
  let fail = true
  state.request.mockImplementation(async (_document, variables) => {
    if (!variables.action) return { communitySubscriptionChoice: { postAvailable: true, current } }
    if (fail) {
      fail = false
      throw new Error('network')
    }
    current =
      variables.action === 'CANCEL'
        ? null
        : {
            subscriptionId: '8',
            revision: variables.revision + 1,
            paused: variables.action === 'PAUSE',
          }
    return {
      updateCommunitySubscription: {
        current,
        receipt: { subscriptionId: '8', revision: variables.revision + 1 },
      },
    }
  })
  renderPanel()
  fireEvent.click(await screen.findByText('订阅社区'))
  const checkbox = await screen.findByRole('checkbox')
  fireEvent.click(checkbox)
  fireEvent.click(screen.getByText('确认订阅'))
  await screen.findByRole('alert')
  await waitFor(() => expect(screen.getByText('确认订阅')).toBeEnabled())
  fireEvent.click(screen.getByText('确认订阅'))
  await waitFor(() => expect(screen.getByText('暂停')).toBeEnabled())
  fireEvent.click(screen.getByText('暂停'))
  await waitFor(() => expect(screen.getByText('恢复')).toBeEnabled())
  fireEvent.click(screen.getByText('恢复'))
  await waitFor(() => expect(screen.getByText('暂停')).toBeEnabled())
  fireEvent.click(checkbox)
  fireEvent.click(screen.getByText('取消订阅'))
  await screen.findByText('订阅社区')
  const actions = state.request.mock.calls.map(([, variables]) => variables).filter((v) => v.action)
  expect(
    actions.map(({ action, subscriptionId, revision }) => [action, subscriptionId, revision]),
  ).toEqual([
    ['SELECT', '0', 0],
    ['SELECT', '0', 0],
    ['PAUSE', '8', 1],
    ['RESUME', '8', 2],
    ['CANCEL', '8', 3],
  ])
  expect(actions[0].commandId).toBe(actions[1].commandId)
})

test('本人列表按页切换社区，订阅者页只读取选中社区', async () => {
  state.request.mockImplementation(async (_document, variables) => {
    if (!variables.pagi)
      return { communitySubscriptionChoice: { postAvailable: true, current: null } }
    if (variables.community)
      return {
        pagedCommunitySubscribers: {
          entries: [{ login: 'reader' }],
          pageInfo: { hasNextPage: false },
        },
      }
    const first = variables.pagi.offset.page === 1
    return {
      pagedOwnCommunitySubscriptions: {
        entries: [{ slug: first ? 'home' : 'other', title: first ? 'Home' : 'Other' }],
        pageInfo: { hasNextPage: first },
      },
    }
  })
  renderPanel()
  fireEvent.click(await screen.findByText('订阅社区'))
  fireEvent.click(screen.getByText('我的订阅'))
  fireEvent.click(await screen.findByText('下一页'))
  fireEvent.click(await screen.findByText('Other'))
  fireEvent.click(screen.getByText('订阅者'))
  expect(await screen.findByText('reader')).toBeVisible()
  expect(state.request).toHaveBeenCalledWith(
    expect.anything(),
    {
      community: 'other',
      pagi: { offset: { page: 1, size: 20 } },
    },
    expect.objectContaining({ accountScope: 'a' }),
  )
})

test('帖子选项按账号及绑定独立读回，失败重试复用命令身份', async () => {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  const panel = () => (
    <QueryClientProvider client={client}>
      <PostSubscription innerId={23} />
    </QueryClientProvider>
  )
  const commands: string[] = []
  state.request.mockImplementation(async (_document, variables, { accountScope }) => {
    if (variables.commandId) {
      commands.push(variables.commandId)
      expect(variables.scopeRef).toBe('19')
      if (commands.length === 1) throw new Error('连接中断')
      return { updatePostSubscription: { receipt: { subscriptionId: '31', revision: 1 } } }
    }
    const selected =
      accountScope === 'a' && variables.option === 'POST_COMMENT' && commands.length > 1
    return {
      postSubscriptionChoice: {
        scopeRef: '19',
        current: selected ? { subscriptionId: '31', revision: 1, paused: false } : null,
      },
    }
  })
  const view = render(panel())
  expect(await screen.findByText('新引用 · 站内通知')).toBeVisible()
  expect(state.request.mock.calls.map((call) => call[1].option)).toContain('POST_REFERENCE')
  fireEvent.click((await screen.findAllByText('订阅'))[0])
  await screen.findByRole('alert')
  await waitFor(() => expect(screen.getAllByText('订阅')[0]).toBeEnabled())
  fireEvent.click(screen.getAllByText('订阅')[0])
  await screen.findByText('取消订阅')
  expect(commands).toHaveLength(2)
  expect(commands[0]).toBe(commands[1])
  state.accountScope = 'b'
  view.rerender(panel())
  await waitFor(() => expect(screen.getAllByText('订阅')).toHaveLength(3))
  expect(screen.queryByText('取消订阅')).toBeNull()
})

test('文档入口只请求当前文档发布选项', async () => {
  state.request.mockResolvedValue({ postSubscriptionChoice: { scopeRef: '19', current: null } })
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  render(
    <QueryClientProvider client={client}>
      <PostSubscription innerId={23} thread='DOC' />
    </QueryClientProvider>,
  )
  expect(await screen.findByText('文档发布 · 站内通知')).toBeVisible()
  expect(state.request).toHaveBeenCalledTimes(1)
  expect(state.request.mock.calls[0][1]).toEqual({
    article: { community: 'home', innerId: 23, thread: 'DOC' },
    option: 'DOC_RELEASE',
  })
})

test('工单入口按公开路径读取进展选项并提交原绑定', async () => {
  state.request.mockResolvedValueOnce({
    ticketSubscriptionChoice: { scopeRef: '19', current: null },
  })
  state.request.mockResolvedValueOnce({
    updateTicketSubscription: { receipt: { subscriptionId: '31', revision: 1 } },
  })
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  render(
    <QueryClientProvider client={client}>
      <PostSubscription innerId={23} thread='TICKET' />
    </QueryClientProvider>,
  )
  expect(await screen.findByText('工单进展 · 站内通知')).toBeVisible()
  expect(state.request.mock.calls[0][1]).toEqual({ community: 'home', innerId: 23 })
  fireEvent.click(screen.getByText('订阅'))
  await waitFor(() =>
    expect(state.request.mock.calls[1][1]).toMatchObject({
      community: 'home',
      innerId: 23,
      scopeRef: '19',
      subscriptionId: '0',
      revision: 0,
      action: 'SELECT',
    }),
  )
})

test.each(['POST', 'DOC'] as const)(
  '%s 撤权后重新打开隐藏旧选择，重授后读取新关系',
  async (thread) => {
    const client = new QueryClient({ defaultOptions: { queries: { staleTime: Infinity } } })
    const open = () =>
      render(
        <QueryClientProvider client={client}>
          <PostSubscription thread={thread} innerId={23} />
        </QueryClientProvider>,
      )
    state.request.mockResolvedValue({
      postSubscriptionChoice: { scopeRef: '19', current: { subscriptionId: '31', revision: 1 } },
    })
    const first = open()
    await screen.findAllByText('取消订阅')
    first.unmount()
    state.request.mockResolvedValue({ postSubscriptionChoice: null })
    const revoked = open()
    await waitFor(() => expect(client.isFetching()).toBe(0))
    expect(screen.queryByText('取消订阅')).toBeNull()
    expect(screen.queryByText('订阅')).toBeNull()
    revoked.unmount()
    state.request.mockResolvedValue({ postSubscriptionChoice: { scopeRef: '19', current: null } })
    open()
    await screen.findAllByText('订阅')
    expect(screen.queryByText('取消订阅')).toBeNull()
  },
)
