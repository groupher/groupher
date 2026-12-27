import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import type { ReactNode } from 'react'

import CommunitySubscription from '.'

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
