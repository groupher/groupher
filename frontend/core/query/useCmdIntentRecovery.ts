'use client'

import { useQueryClient } from '@tanstack/react-query'
import { useCallback, useEffect, useLayoutEffect, useMemo, useState } from 'react'

import type { TArticle } from '~/spec'
import useAccount from '~/stores/account/hooks'
import useAccountRequest from '~/stores/account/useAccountRequest'

import { articlePathKey, articlePathOf } from './articlePath'
import {
  isCmdIntentRetryable,
  nextCmdIntentLeaseExpiry,
  recoverAccountIntents,
  subscribeCmdIntentChanges,
} from './mutation/cmdIntent'
import type { TCmdIntent } from './mutation/cmdIntent'
import {
  COMMENT_INTENT_OPERATIONS,
  discardCommentIntent,
  reinsertPendingComment,
  retryCommentIntent,
} from './mutation/cmdIntent/commentRecovery'

/**
 * Recovers `unknown` command intents for the current article and re-inserts
 * their optimistic comment rows, so a comment lost to a transport failure or a
 * crash before the response arrives stays visible across a refresh and can be
 * retried with its original commandId.
 */
export default function useCmdIntentRecovery(article: TArticle | null | undefined) {
  const queryClient = useQueryClient()
  const account = useAccount()
  const accountScope = account.accountScope
  const accountRequest = useAccountRequest()

  const articleKey = useMemo(() => {
    if (!article) return ''
    const path = articlePathOf(article)
    if (!path.community || !path.innerId || !path.thread) return ''
    return articlePathKey(path)
  }, [article])

  const [intents, setIntents] = useState<TCmdIntent[]>([])

  // Load and flip in-flight intents once per account + article, then keep the
  // set live: a timeout in this page (or a sibling tab's lease expiring) must
  // surface the retry affordance without a manual refresh.
  useEffect(() => {
    if (!accountScope || !articleKey) return
    let cancelled = false
    let timer: ReturnType<typeof setTimeout> | null = null

    const scheduleLeaseScan = (): void => {
      void nextCmdIntentLeaseExpiry(accountScope).then((deadline) => {
        if (cancelled || deadline === null) return
        if (timer !== null) clearTimeout(timer)
        timer = setTimeout(
          () => {
            timer = null
            scan()
          },
          Math.max(0, deadline - Date.now()) + 250,
        )
      })
    }

    const scan = (): void => {
      void recoverAccountIntents(accountScope).then((recovered) => {
        if (cancelled) return
        setIntents(
          recovered.filter(
            (intent) =>
              COMMENT_INTENT_OPERATIONS.has(intent.operation) && isCmdIntentRetryable(intent),
          ),
        )
        scheduleLeaseScan()
      })
    }

    // A tab that was idle when another tab created the command has no local
    // listener to fire: rescan when this tab becomes visible again.
    const onVisible = (): void => {
      if (document.visibilityState === 'visible') scan()
    }

    scan()
    const unsubscribe = subscribeCmdIntentChanges(scan)
    window.addEventListener('focus', scan)
    document.addEventListener('visibilitychange', onVisible)

    return () => {
      cancelled = true
      unsubscribe()
      window.removeEventListener('focus', scan)
      document.removeEventListener('visibilitychange', onVisible)
      if (timer !== null) clearTimeout(timer)
    }
  }, [accountScope, articleKey])

  // Derive the current article's intents so a previous article's rows never
  // leak into the next feed (no state reset needed on navigation).
  const pending = useMemo(
    () =>
      articleKey
        ? intents.filter(
            (intent) => intent.accountScope === accountScope && intent.targetKey === articleKey,
          )
        : [],
    [intents, articleKey, accountScope],
  )

  // Re-insert pending rows, re-running on query-cache churn so a row lands once
  // the comment feed query finishes loading. Insertion is idempotent per command.
  useLayoutEffect(() => {
    if (!accountScope || pending.length === 0) return
    const cache = queryClient.getQueryCache()
    let cancelled = false
    const reinsert = (): void => {
      if (cancelled) return
      for (const intent of pending)
        void reinsertPendingComment(queryClient, intent, () => !cancelled)
    }
    reinsert()
    const unsubscribe = cache.subscribe((event) => {
      if (event.type === 'added' || event.type === 'updated') reinsert()
    })
    return () => {
      cancelled = true
      unsubscribe()
    }
  }, [accountScope, pending, queryClient])

  const retry = useCallback(
    (commandId: string): Promise<unknown> => {
      if (!accountScope) return Promise.resolve(null)
      const { signal } = accountRequest()
      return retryCommentIntent(queryClient, accountScope, commandId, signal).catch((error) => {
        if (signal.aborted) return null
        throw error
      })
    },
    [accountRequest, accountScope, queryClient],
  )

  const clearPending = useCallback((commandId: string): void => {
    setIntents((prev) => prev.filter((intent) => intent.commandId !== commandId))
  }, [])

  const discard = useCallback(
    async (commandId: string): Promise<boolean> => {
      if (!accountScope) return false
      const discarded = await discardCommentIntent(queryClient, accountScope, commandId)
      if (discarded) clearPending(commandId)
      return discarded
    },
    [accountScope, queryClient, clearPending],
  )

  return { pending, retry, discard, clearPending }
}
