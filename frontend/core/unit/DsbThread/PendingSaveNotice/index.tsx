'use client'

import { COMMAND_ACCOUNT_MISMATCH } from '@groupher/contracts/headers'
import { useQueryClient } from '@tanstack/react-query'
import { useEffect, useState } from 'react'

import useTrans from '~/hooks/useTrans'
import { invalidate, QueryInvalidation } from '~/query/invalidation'
import {
  isCmdIntentRetryable,
  nextCmdIntentLeaseExpiry,
  readCmdIntentErrorCode,
  subscribeCmdIntentChanges,
  type TCmdIntent,
} from '~/query/mutation/cmdIntent'
import {
  findDashboardIntents,
  retryDashboardIntent,
} from '~/query/mutation/cmdIntent/dashboardRecovery'
import type { TThread } from '~/spec'
import useAccount from '~/stores/account/hooks'
import useAccountRequest from '~/stores/account/useAccountRequest'
import useCommunity from '~/stores/community/hooks'
import Button from '~/ui/Buttons/Button'
import { toast } from '~/ui/Toaster'

import useSalon from './salon'

const blockedByOf = (error: unknown): string | null => {
  const details = (error as { details?: { blockedBy?: unknown } } | null)?.details
  return typeof details?.blockedBy === 'string' ? details.blockedBy : null
}

// Another tab owns the lease; its attempt will settle the result there, so this
// is a wait, not a failure of this retry.
const claimedElsewhereOf = (error: unknown): boolean => {
  const details = (error as { details?: { outcome?: unknown } } | null)?.details
  return details?.outcome === 'lease_held'
}

/**
 * Surfaces Dashboard commands whose result was lost before the browser saw it,
 * and re-sends them with their original command id and input.
 */
export default function PendingSaveNotice() {
  const { accountScope } = useAccount()
  const accountRequest = useAccountRequest()
  const { slug } = useCommunity()
  const queryClient = useQueryClient()
  const { t } = useTrans()
  const s = useSalon()

  const [intents, setIntents] = useState<readonly TCmdIntent[]>([])
  const [retrying, setRetrying] = useState(false)

  const pending = intents.filter(
    (intent) =>
      intent.accountScope === accountScope &&
      (intent.target as { community?: string } | undefined)?.community === slug,
  )
  const retryable = pending.filter((intent) => isCmdIntentRetryable(intent))
  const parked = pending.filter((intent) => !isCmdIntentRetryable(intent))

  // Keep the notice live: a timeout in this page, a sibling tab's lease
  // expiring, or another save finishing all change the recovery set.
  useEffect(() => {
    if (!accountScope || !slug) return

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
      void findDashboardIntents(accountScope, slug).then((rows) => {
        if (cancelled) return
        setIntents(rows)
        scheduleLeaseScan()
      })
    }

    // A tab that was idle when another tab created a command has no local
    // subscription to fire (listeners are per JS module): rescan when it
    // becomes visible again so the entry cannot stay hidden forever.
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
  }, [accountScope, slug])

  const retry = async (): Promise<void> => {
    if (!accountScope || !slug || retryable.length === 0) return

    const { signal } = accountRequest()
    setRetrying(true)
    let failed = false
    let stale = false
    // A theme selection must not overtake a custom-palette save that has not
    // been confirmed: the save also activates the custom preset, so a confirmed
    // selection followed by a late save would switch the active theme back.
    const blockedTargets = new Set<string>()
    try {
      // Replay oldest first: a theme save and a later theme selection are
      // independent writes, so applying the selection first would leave the
      // saved palette unselected.
      for (const intent of [...retryable].sort((left, right) => left.createdAt - right.createdAt)) {
        if (signal.aborted) return
        if (
          intent.operation === 'dashboard.select_theme_preset' &&
          blockedTargets.has(intent.targetKey)
        ) {
          continue
        }

        try {
          const sent = await retryDashboardIntent(accountScope, intent.commandId, { signal })
          if (signal.aborted) return
          // The record vanished or stopped being replayable between the scan and
          // this click (another tab won the race); the rescan in `finally`
          // reflects that, so report it instead of silently doing nothing.
          if (sent === null) {
            stale = true
            continue
          }
          const target = intent.target as { thread?: TThread } | undefined
          if (intent.operation === 'tags.reindex_across_groups' && target?.thread) {
            await invalidate(queryClient, QueryInvalidation.article.tagGroups(slug, target.thread))
          }
        } catch (error) {
          if (signal.aborted || readCmdIntentErrorCode(error) === COMMAND_ACCOUNT_MISMATCH) return
          if (intent.operation === 'dashboard.save_custom_theme_preset') {
            blockedTargets.add(intent.targetKey)
          }
          // A dependent that is still waiting for its predecessor was not
          // attempted; a sibling tab's in-flight attempt is not a failure here.
          if (blockedByOf(error) === null && !claimedElsewhereOf(error)) failed = true
        }
      }
      if (!signal.aborted)
        await invalidate(queryClient, QueryInvalidation.community.dashboard(slug))
    } finally {
      setRetrying(false)
      if (!signal.aborted) {
        const recovered = await findDashboardIntents(accountScope, slug)
        if (!signal.aborted) setIntents(recovered)
      }
    }

    if (signal.aborted) return
    if (failed) toast(t('dsb.pending_save.retry_failed'), 'error')
    else if (stale) toast(t('dsb.pending_save.stale'))
  }

  if (pending.length === 0) return null

  return (
    <div className={s.wrapper} data-testid='dsb-pending-save-notice'>
      {retryable.length > 0 && <span className={s.message}>{t('dsb.pending_save.hint')}</span>}
      {retryable.length > 0 && (
        <Button ghost noBorder size='small' loading={retrying} onClick={() => void retry()}>
          {t('dsb.pending_save.retry')}
        </Button>
      )}
      {parked.length > 0 && (
        <span className={s.parked}>{t('dsb.pending_save.parked', { count: parked.length })}</span>
      )}
    </div>
  )
}
