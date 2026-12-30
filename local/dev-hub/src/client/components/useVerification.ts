import type { VerificationIndex, VerificationRow } from '@shared/verification'
import { useEffect, useState } from 'react'

/** 以运行和尝试号定位证据，避免列表重排影响选择。 */
export function attemptKey(row: VerificationRow) {
  return `${encodeURIComponent(row.id)}/${row.attempt}`
}

/** 优先展示最近的活动尝试，已固定的尝试即使暂时缺失也保留。 */
export function selectAttempt(index: VerificationIndex, pinned: string) {
  const runs = [...index.runs].sort((a, b) => b.startedAt - a.startedAt || b.attempt - a.attempt)
  const active = runs.filter((row) => row.state === 'running' || row.state === 'planned')
  const historical = runs.filter((row) => !active.includes(row))
  const selected = pinned
    ? runs.find((row) => attemptKey(row) === pinned)
    : (active[0] ?? historical[0])
  return { active, historical, selected }
}

type Result<T> = { path: string; data?: T; failed: boolean; readAt?: number }

/** 串行读取快照，切换尝试时取消旧请求，超时或失败后自动恢复。 */
export function useVerification<T>(path: string, refresh: number) {
  const [result, setResult] = useState<Result<T>>()
  useEffect(() => {
    if (!path) return
    const controller = new AbortController()
    let timer: ReturnType<typeof setTimeout>
    async function poll() {
      try {
        const response = await fetch(path, {
          cache: 'no-store',
          signal: AbortSignal.any([controller.signal, AbortSignal.timeout(10000)]),
        })
        if (!response.ok) throw new Error()
        const data = await response.json()
        if (!controller.signal.aborted) setResult({ path, data, failed: false, readAt: Date.now() })
      } catch {
        if (!controller.signal.aborted)
          setResult((previous) => ({
            ...(previous?.path === path ? previous : {}),
            path,
            failed: true,
          }))
      }
      if (!controller.signal.aborted) timer = setTimeout(poll, 3000)
    }
    void poll()
    return () => {
      controller.abort()
      clearTimeout(timer)
    }
  }, [path, refresh])
  return result?.path === path ? result : undefined
}
