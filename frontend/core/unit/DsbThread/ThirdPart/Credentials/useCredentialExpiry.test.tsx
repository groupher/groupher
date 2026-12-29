import { act, renderHook } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'

import useCredentialExpiry from './useCredentialExpiry'

afterEach(() => vi.useRealTimers())

const start = Date.UTC(2026, 11, 12)
const entry = (seconds: number) => ({
  status: 'ACTIVE',
  expiresAt: new Date(start + seconds * 1000).toISOString(),
})

it('refetches once per crossed deadline, including simultaneous expiries', () => {
  vi.useFakeTimers()
  vi.setSystemTime(start)
  const refetch = vi.fn().mockResolvedValue(undefined)
  const entries = [
    entry(-1),
    entry(10),
    entry(10),
    entry(20),
    { ...entry(5), revokedAt: 'revoked' },
  ]
  const { rerender } = renderHook(
    ({ rows }) => useCredentialExpiry(rows, refetch, 'MCP', 'owner', 1),
    {
      initialProps: { rows: entries },
    },
  )

  act(() => vi.advanceTimersByTime(9000))
  expect(refetch).toHaveBeenCalledTimes(0)
  act(() => vi.advanceTimersByTime(1000))
  expect(refetch).toHaveBeenCalledTimes(1)
  rerender({ rows: [...entries] })
  act(() => vi.advanceTimersByTime(9000))
  expect(refetch).toHaveBeenCalledTimes(1)
  act(() => vi.advanceTimersByTime(1000))
  expect(refetch).toHaveBeenCalledTimes(2)
  rerender({ rows: [...entries] })
  act(() => vi.advanceTimersByTime(60000))
  expect(refetch).toHaveBeenCalledTimes(2)
})

it('cancels the previous page and the unmounted page', () => {
  vi.useFakeTimers()
  vi.setSystemTime(start)
  const refetch = vi.fn().mockResolvedValue(undefined)
  const { rerender, unmount } = renderHook(
    ({ rows, page }) => useCredentialExpiry(rows, refetch, 'MCP', 'owner', page),
    {
      initialProps: { rows: [entry(5)], page: 1 },
    },
  )
  rerender({ rows: [entry(15)], page: 2 })
  act(() => vi.advanceTimersByTime(6000))
  expect(refetch).not.toHaveBeenCalled()
  unmount()
  act(() => vi.advanceTimersByTime(20000))
  expect(refetch).not.toHaveBeenCalled()
})
