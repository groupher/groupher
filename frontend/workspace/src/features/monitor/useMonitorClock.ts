import { useEffect, useState } from 'react'

import { localDay } from '~/unit/MonitorGroups/periods'

/** 按真实分钟刷新期限和本地自然日，避免午夜后沿用失效分组与游标。 */
export default function useMonitorClock() {
  const [now, setNow] = useState(Date.now)
  useEffect(() => {
    const timer = window.setTimeout(() => setNow(Date.now()), 60_000 - (Date.now() % 60_000))
    return () => window.clearTimeout(timer)
  }, [now])
  return { now, day: localDay(new Date(now)) }
}
