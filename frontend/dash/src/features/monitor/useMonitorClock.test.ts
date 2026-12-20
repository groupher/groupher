import { act, renderHook } from '@testing-library/react'
import { afterEach, expect, test, vi } from 'vitest'

import useMonitorClock from './useMonitorClock'

afterEach(() => {
  vi.useRealTimers()
  vi.unstubAllEnvs()
})

test('本地午夜刷新分钟时钟，已挂载页面不会继续使用昨天的自然日', () => {
  vi.stubEnv('TZ', 'UTC')
  vi.useFakeTimers()
  vi.setSystemTime(new Date('2026-12-17T23:59:50Z'))
  const { result } = renderHook(useMonitorClock)
  expect(result.current.day).toBe('2026-12-17')
  act(() => vi.advanceTimersByTime(10_000))
  expect(result.current.day).toBe('2026-12-18')
  expect(result.current.now).toBe(Date.parse('2026-12-18T00:00:00Z'))
})
