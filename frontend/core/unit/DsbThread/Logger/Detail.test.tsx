import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'

import { browserGraphQLRequest } from '~/graphql/client'
import { communityLog } from '~/schemas/pages/logger'

import Detail from './Detail'

const account = vi.hoisted(() => ({ scope: 'actor-1' as string | null }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: account.scope }) }))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: vi.fn(async () => ({})) }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
afterEach(cleanup)

describe('日志详情账号绑定', () => {
  it('当前账号和账号切换后的请求都携带对应的 accountScope', async () => {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: 0 } } })
    const variables = { community: 'home', eventId: '12345678-1234-1234-1234-123456789abc' }
    const element = () => (
      <QueryClientProvider client={client}>
        <Detail {...variables} title='event' />
      </QueryClientProvider>
    )
    const view = render(element())
    const details = screen.getByRole('button').closest('details')!
    details.open = true
    fireEvent(details, new Event('toggle'))
    await waitFor(() =>
      expect(browserGraphQLRequest).toHaveBeenCalledWith(communityLog, variables, {
        accountScope: 'actor-1',
      }),
    )
    account.scope = 'actor-2'
    view.rerender(element())
    await waitFor(() =>
      expect(browserGraphQLRequest).toHaveBeenCalledWith(communityLog, variables, {
        accountScope: 'actor-2',
      }),
    )
    const callsBeforeLogout = vi.mocked(browserGraphQLRequest).mock.calls.length
    account.scope = null
    view.rerender(element())
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0))
    })
    expect(browserGraphQLRequest).toHaveBeenCalledTimes(callsBeforeLogout)
    expect(
      vi.mocked(browserGraphQLRequest).mock.calls.every(([, , options]) => options?.accountScope),
    ).toBe(true)
  })
})
