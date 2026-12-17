import {
  cmdIntentRepository,
  isCmdIntentRetryable,
  recoverAccountIntents,
  retryCmdIntent,
} from './index'
import type { TCmdIntent, TCmdIntentOptions, TCmdIntentSendResult } from './index'

/** The four receipt-backed Dashboard/community commands migrated in batch 2a. */
export const DASHBOARD_INTENT_OPERATIONS: ReadonlySet<string> = new Set([
  'dashboard.update_section',
  'dashboard.save_custom_theme_preset',
  'dashboard.select_theme_preset',
  'tags.reindex_across_groups',
])

/**
 * Re-sends a persisted Dashboard intent with its original commandId and input.
 * Returns null when the intent is not retryable, not owned by the account, or
 * cannot be rebuilt (unknown field/operation).
 */
export const retryDashboardIntent = async (
  accountScope: string,
  commandId: string,
  options: TCmdIntentOptions = {},
): Promise<TCmdIntentSendResult<unknown> | null> => {
  const repository = options.repository || cmdIntentRepository
  const intent = await repository.get(commandId)
  if (!intent || intent.accountScope !== accountScope) return null
  if (!isCmdIntentRetryable(intent)) return null
  const { executorForIntent } = await import('./dashboardRecoveryExecutor')
  const executor = executorForIntent(intent, options.signal)
  if (!executor) return null
  return retryCmdIntent(commandId, accountScope, executor, options)
}

/**
 * Lists this account's Dashboard/community intents for one community that are
 * still part of the recovery set (`unknown` or never-sent `pending`). Callers
 * split retryable vs. parked-only entries with `isCmdIntentRetryable`.
 *
 * Flips expired `sending` leases first (`recoverAccountIntents`), so a sibling
 * tab's crashed attempt becomes visible here once its lease expires — the
 * lease-expiry timer would otherwise have nothing left to schedule.
 */
export const findDashboardIntents = async (
  accountScope: string,
  community: string,
  options: TCmdIntentOptions = {},
): Promise<TCmdIntent[]> => {
  const intents = await recoverAccountIntents(accountScope, options)
  return intents.filter(
    (intent) =>
      DASHBOARD_INTENT_OPERATIONS.has(intent.operation) &&
      (intent.target as { community?: string } | undefined)?.community === community,
  )
}
