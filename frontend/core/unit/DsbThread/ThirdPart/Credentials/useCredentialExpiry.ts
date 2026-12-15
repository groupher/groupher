import { useLayoutEffect, useState } from 'react'

type Entry = { status: string; expiresAt: string; revokedAt?: string | null }

/** Samples local time on list arrival and refetches once per future expiry group. */
export default function useCredentialExpiry(
  entries: readonly Entry[] | undefined,
  refetch: () => Promise<unknown>,
  mode: string,
  accountScope: string,
  page: number,
) {
  const [observedAt, setObservedAt] = useState(Date.now)
  useLayoutEffect(() => {
    const now = Date.now()
    setObservedAt(now)
    const deadlines = (entries ?? [])
      .filter((entry) => entry.status === 'ACTIVE' && !entry.revokedAt)
      .map((entry) => Date.parse(entry.expiresAt))
      .filter((expiry) => expiry > now)
      .sort((a, b) => a - b)

    let next = 0
    let timer: ReturnType<typeof setTimeout>
    function schedule() {
      if (next === deadlines.length) return
      // Browser timers use a signed 32-bit delay. Recheck long-lived credentials in chunks.
      timer = setTimeout(
        () => {
          const current = Date.now()
          if (deadlines[next] <= current) {
            while (next < deadlines.length && deadlines[next] <= current) next++
            setObservedAt(current)
            void refetch()
          }
          schedule()
        },
        Math.min(deadlines[next] - Date.now(), 2_147_483_647),
      )
    }
    schedule()
    return () => clearTimeout(timer)
  }, [entries, refetch, mode, accountScope, page])
  return observedAt
}
