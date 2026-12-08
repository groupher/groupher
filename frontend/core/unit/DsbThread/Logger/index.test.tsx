import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

import Logger from './index'

const state = vi.hoisted(() => ({
  gate: { loading: false, error: null },
  allowed: true,
  userAllowed: true,
  login: '',
  invalidFilter: false,
  emptySelection: false,
  slug: 'home',
  level: '',
  ticketId: '',
  selection: undefined,
  window: { after: '2026-12-01T00:00:00.000Z', before: '2026-12-08T00:00:00.000Z' },
  stats: {
    isError: false,
    data: { communityLogStats: { buckets: [], retainedAfter: '2026-11-08T00:00:00Z' } },
    refetch: vi.fn(),
  },
  list: {
    isError: false,
    isPending: false,
    data: {
      pagedCommunityLogs: {
        entries: [],
        hasNextPage: false,
        endCursor: null,
        retainedAfter: '2026-11-08T00:00:00Z',
      },
    },
    refetch: vi.fn(),
  },
  setLogin: vi.fn(),
  setLevel: vi.fn(),
  setTicketId: vi.fn(),
  update: vi.fn(),
  setSelection: vi.fn(),
  setWindow: vi.fn(),
  setCursor: vi.fn(),
  refresh: vi.fn(),
}))
vi.mock('./useLogic', () => ({ default: () => state }))
vi.mock('./salon', () => ({ default: () => ({}) }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
afterEach(cleanup)
beforeEach(() => {
  state.userAllowed = true
  state.login = ''
  state.invalidFilter = false
  state.emptySelection = false
  state.list.isPending = false
  state.selection = undefined
  vi.clearAllMocks()
})

const props = () => ({ search: {}, onSearch: vi.fn(), onCommunity: vi.fn() })

describe('日志筛选页面恢复', () => {
  it('没有用户查询授权时提供清除共享 login 的入口', () => {
    state.userAllowed = false
    state.login = 'alice'
    render(<Logger {...props()} />)
    fireEvent.click(screen.getByRole('button', { name: 'logger.clearUser' }))
    expect(state.setLogin).toHaveBeenCalledExactlyOnceWith('')
  })

  it('非法筛选可以清除并重置游标', () => {
    state.invalidFilter = true
    const input = props()
    render(<Logger {...input} />)
    fireEvent.click(screen.getByRole('button', { name: 'logger.clearFilters' }))
    expect(input.onSearch).toHaveBeenCalledWith(
      expect.objectContaining({ jobId: undefined, cursor: undefined, before: undefined }),
    )
  })

  it('概览和结束日期显示与恢复的 UTC 时间窗一致', () => {
    render(<Logger {...props()} />)
    expect(
      (screen.getByRole('combobox', { name: 'logger.overview' }) as HTMLSelectElement).value,
    ).toBe('7')
    expect((screen.getByLabelText('logger.end') as HTMLInputElement).value).toBe('2026-12-07')
  })
  it('无交集选区显示空状态，仍可清除选区', () => {
    state.list.isPending = true
    Object.assign(state, {
      emptySelection: true,
      selection: { after: '2026-10-01T00:00:00Z', before: '2026-10-02T00:00:00Z' },
    })
    render(<Logger {...props()} />)
    expect(screen.getByText('logger.empty')).toBeTruthy()
    expect(screen.queryByText('logger.loading')).toBeNull()
    expect(screen.getByRole('button', { name: 'logger.clear' })).toBeTruthy()
  })
})
