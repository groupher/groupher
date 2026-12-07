import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { act, renderHook, waitFor } from '@testing-library/react'
import { useState, type ReactNode } from 'react'
import { beforeEach, describe, expect, it, vi } from 'vitest'

import { browserGraphQLRequest } from '~/graphql/client'
import { pagedCommunityLogs } from '~/schemas/pages/logger'

import type { TLogSearch } from './spec'
import useLogic from './useLogic'

vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: vi.fn(async () => ({})) }))
vi.mock('~/hooks/useGate', () => ({
  default: () => ({ can: () => true, loading: false, error: null }),
}))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'actor-1' }) }))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ slug: 'home', ref: 'cm_home' }) }))

const request = vi.mocked(browserGraphQLRequest)
const wrapper = () => {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: 0 } } })
  return function Wrapper({ children }: { children: ReactNode }) {
    return <QueryClientProvider client={client}>{children}</QueryClientProvider>
  }
}
const overview = { after: '2026-12-01T12:00:00.000Z', before: '2026-12-08T12:00:00.000Z' }

beforeEach(() => request.mockClear())

describe('日志选区与刷新', () => {
  it.each([
    [
      '2026-12-01T00:00:00.000Z',
      '2026-12-02T00:00:00.000Z',
      overview.after,
      '2026-12-02T00:00:00.000Z',
    ],
    [
      '2026-12-08T00:00:00.000Z',
      '2026-12-09T00:00:00.000Z',
      '2026-12-08T00:00:00.000Z',
      overview.before,
    ],
  ])('选择边缘日桶时仅查询概览内的交集', (selectedAfter, selectedBefore, after, before) => {
    const { result } = renderHook(
      () =>
        useLogic({
          search: { ...overview, selectedAfter, selectedBefore },
          onSearch: vi.fn(),
          onCommunity: vi.fn(),
        }),
      { wrapper: wrapper() },
    )
    expect(result.current.filter).toEqual({ after, before })
  })

  it('刷新历史选区会重取列表，即使列表时间窗没有改变', async () => {
    const { result } = renderHook(
      () => {
        const [search, setSearch] = useState<TLogSearch>({
          ...overview,
          selectedAfter: '2026-12-02T00:00:00.000Z',
          selectedBefore: '2026-12-03T00:00:00.000Z',
        })
        return useLogic({
          search,
          onSearch: (patch) => setSearch((old) => ({ ...old, ...patch })),
          onCommunity: vi.fn(),
        })
      },
      { wrapper: wrapper() },
    )
    const listCalls = () =>
      request.mock.calls.filter(([document]) => document === pagedCommunityLogs)
    await waitFor(() => expect(listCalls()).toHaveLength(1))
    await waitFor(() => expect(result.current.list.isSuccess).toBe(true))
    const filter = result.current.filter
    act(() => result.current.refresh())
    await waitFor(() => expect(listCalls()).toHaveLength(2))
    expect(result.current.filter).toEqual(filter)
  })
})
