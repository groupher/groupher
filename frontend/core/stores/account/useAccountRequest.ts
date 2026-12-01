'use client'

import { useCallback, useLayoutEffect, useRef } from 'react'

import useAccount from './hooks'

/** Captures a request's account until it changes, even if the original account signs back in. */
export default function useAccountRequest() {
  const { accountScope } = useAccount()
  const current = useRef<{ scope: string | null; signal: AbortSignal } | null>(null)

  useLayoutEffect(() => {
    const controller = new AbortController()
    current.current = { scope: accountScope, signal: controller.signal }
    return () => controller.abort()
  }, [accountScope])

  return useCallback(() => {
    const account = current.current
    if (!accountScope || account?.scope !== accountScope || account.signal.aborted) {
      throw Object.assign(new Error('The account session is not ready. Please try again.'), {
        code: 'account_session_not_ready' as const,
      })
    }
    return { accountScope, signal: account.signal }
  }, [accountScope])
}
