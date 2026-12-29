import { localDayBoundary } from '~/unit/MonitorGroups/periods'

/** 将用户本地自然日转换成连续 UTC 小时桶；夏令时日保留实际 23/25 小时。 */
export function apiDayWindow(day: string) {
  const after = localDayBoundary(day)
  const before = localDayBoundary(day, 1)
  const end = Date.parse(before)
  const buckets: { windowStart: string; windowEnd: string }[] = []
  for (let start = Date.parse(after); start < end; start += 3_600_000) {
    buckets.push({
      windowStart: new Date(start).toISOString(),
      windowEnd: new Date(Math.min(start + 3_600_000, end)).toISOString(),
    })
  }
  return { after, before, buckets }
}
