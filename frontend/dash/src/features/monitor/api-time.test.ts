import { afterEach, expect, test, vi } from 'vitest'

import { apiDayWindow } from './api-time'

afterEach(() => vi.unstubAllEnvs())

test.each([
  ['2026-03-08', 23, '2026-03-08T05:00:00.000Z', '2026-03-09T04:00:00.000Z'],
  ['2026-11-01', 25, '2026-11-01T04:00:00.000Z', '2026-11-02T05:00:00.000Z'],
])('API 自然日 %s 跨夏令时后保留真实桶数 %s', (day, hours, after, before) => {
  vi.stubEnv('TZ', 'America/New_York')
  const window = apiDayWindow(day)
  expect(window.after).toBe(after)
  expect(window.before).toBe(before)
  expect(window.buckets).toHaveLength(hours)
  expect(window.buckets[0].windowStart).toBe(after)
  expect(window.buckets.at(-1)?.windowEnd).toBe(before)
  expect(
    window.buckets.every(
      (bucket, index) => !index || bucket.windowStart === window.buckets[index - 1].windowEnd,
    ),
  ).toBe(true)
})

test('午夜跳时的自然日只包含 23 小时，不延伸到次日 01:00', () => {
  vi.stubEnv('TZ', 'America/Santiago')
  const window = apiDayWindow('2026-09-06')
  expect(window.after).toBe('2026-09-06T04:00:00.000Z')
  expect(window.before).toBe('2026-09-07T03:00:00.000Z')
  expect(window.buckets).toHaveLength(23)
})
