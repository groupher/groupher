'use client'

import { useQueryClient } from '@tanstack/react-query'
import {
  createContext,
  useCallback,
  useContext,
  useMemo,
  useState,
  type PropsWithChildren,
} from 'react'

import type { TArticle } from '~/spec'
import useAccount from '~/stores/account/hooks'

import { discardCommentIntent, retryCommentIntent } from './mutation/cmdIntent/commentRecovery'
import useCmdIntentRecovery from './useCmdIntentRecovery'

type TCmdIntentRetryValue = {
  /** Command ids whose intent is recoverable (`pending` or `unknown`) for this article. */
  pendingIds: ReadonlySet<string>
  retry: (commandId: string) => Promise<unknown>
  /** Abandons the command: drops its pending row and local record. */
  discard: (commandId: string) => Promise<boolean>
  retryingIds: ReadonlySet<string>
}

const CmdIntentRetryContext = createContext<TCmdIntentRetryValue | null>(null)

/** Reads the current article's recoverable command intents and retry affordance. */
export const useCmdIntentRetry = (): TCmdIntentRetryValue | null =>
  useContext(CmdIntentRetryContext)

/**
 * Mounted above a comment feed: recovers `unknown` intents, re-inserts their
 * optimistic rows, and exposes a `retry` that resends the original commandId.
 */
export const CmdIntentRetryProvider = ({
  article,
  children,
}: PropsWithChildren<{ article: TArticle | null | undefined }>) => {
  const queryClient = useQueryClient()
  const account = useAccount()
  const accountScope = account.accountScope
  const { pending, clearPending } = useCmdIntentRecovery(article)
  const [retryingIds, setRetryingIds] = useState<ReadonlySet<string>>(new Set())

  const pendingIds = useMemo(() => new Set(pending.map((intent) => intent.commandId)), [pending])

  const retry = useCallback(
    async (commandId: string): Promise<unknown> => {
      if (!accountScope) return null
      setRetryingIds((prev) => new Set(prev).add(commandId))
      try {
        const result = await retryCommentIntent(queryClient, accountScope, commandId)
        // A reconciled intent was removed from IndexedDB; drop it from the
        // recovery set too, so a later cache update cannot re-insert its
        // pending row next to the confirmed comment (P1-5).
        if (result != null) clearPending(commandId)
        return result
      } finally {
        setRetryingIds((prev) => {
          const next = new Set(prev)
          next.delete(commandId)
          return next
        })
      }
    },
    [accountScope, queryClient, clearPending],
  )

  const discard = useCallback(
    async (commandId: string): Promise<boolean> => {
      if (!accountScope) return false
      const discarded = await discardCommentIntent(queryClient, accountScope, commandId)
      if (discarded) clearPending(commandId)
      return discarded
    },
    [accountScope, queryClient, clearPending],
  )

  const value = useMemo(
    () => ({ pendingIds, retry, discard, retryingIds }),
    [pendingIds, retry, discard, retryingIds],
  )

  return <CmdIntentRetryContext.Provider value={value}>{children}</CmdIntentRetryContext.Provider>
}
