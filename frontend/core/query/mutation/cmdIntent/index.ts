import { COMMAND_ACCOUNT_MISMATCH } from '@groupher/contracts/headers'

import { createCommandHandle } from '../optimistic/execute'
import {
  cmdIntentRepository,
  type TCmdIntentRepository,
  type TCmdIntentWriteScope,
} from './repository'
import {
  CMD_INTENT_SCHEMA_VERSION,
  type TCmdIntent,
  type TCmdIntentCreateInput,
  type TCmdIntentReason,
  type TCmdIntentRecoverableReason,
  type TCmdIntentStatus,
} from './types'

export { cmdIntentRepository } from './repository'
export type { TCmdIntentRepository } from './repository'
export * from './types'

/** Hours a client keeps retrying one command before the server's 24h result window closes. */
export const CMD_INTENT_RETRY_WINDOW_MS = 24 * 60 * 60 * 1000

/**
 * How long a `sending` lease stays exclusive before another tab may reclaim it
 * after a crash. Requests normally complete well under this; it only guards
 * against reclaiming a sibling tab's still-in-flight attempt.
 */
export const CMD_INTENT_LEASE_MS = 30_000

/** Recoverable error codes: resend the original commandId verbatim. */
const RECOVERABLE_CODES: ReadonlySet<string> = new Set([
  'transport_unknown',
  'command_resolution_pending',
])

/** Terminal codes that park the intent as `unknown` (待核对): the server may already hold it. */
const RECONCILE_CODES: ReadonlySet<string> = new Set([
  'command_id_conflict',
  'command_result_unavailable',
  'command_result_expired',
  // A permission denial can arrive from the post-commit read check (Dashboard
  // `present`), so it never proves the write did not commit: park, never reject.
  'permission_denied',
  // Local-only: a newer save already replaced this command.
  'superseded',
])

/**
 * Terminal codes that prove the intent was never submitted (entry validation or
 * permission). These become `rejected` only when no prior attempt was left
 * `unknown`; otherwise the command may already be committed, so it stays `unknown`.
 */
const REJECTABLE_CODES: ReadonlySet<string> = new Set([
  'command_id_required',
  'command_id_invalid',
  'unsupported_command_resource',
  'command_invalid_result',
  'invalid_command_intent',
  // Local ledger failure: the browser could not persist the intent, so the
  // command must not be sent (a lost response would be unrecoverable).
  'storage_unavailable',
])

const TERMINAL_CODES: ReadonlySet<string> = new Set([...RECONCILE_CODES, ...REJECTABLE_CODES])

/**
 * Numeric GraphQL error codes (`extensions.code`) to their semantic reason.
 * The Publisher BFF already maps these to semantic codes, but Dashboard (2b)
 * calls `browserGraphQLRequest` directly, so `extensions.code` is the raw
 * numeric string.
 */
const NUMERIC_CODE_REASON: Readonly<Record<string, TCmdIntentReason>> = {
  '4530': 'command_id_conflict',
  '4531': 'command_resolution_pending',
  '4532': 'command_id_required',
  '4533': 'unsupported_command_resource',
  '4534': 'command_result_unavailable',
  '4535': 'command_id_invalid',
  '4536': 'command_result_expired',
  '4537': 'command_invalid_result',
  '4538': 'invalid_command_intent',
  // Passport action permission denial (CMS.Passport.ErrorCat).
  '4353': 'permission_denied',
  // Gate read-scope permission denial (CMS.Gate.ErrorCat).
  '4616': 'permission_denied',
}

export type TCmdIntentClassification =
  | { outcome: 'recoverable'; reason: TCmdIntentRecoverableReason }
  | { outcome: 'terminal'; reason: TCmdIntentReason }

/** Reads a domain code from an intent, GraphQL, or Publisher error. */
export const readCmdIntentErrorCode = (error: unknown): string | null => {
  if (!error || typeof error !== 'object') return null
  const candidate = error as {
    code?: unknown
    extensions?: { code?: unknown }
    errors?: Array<{ extensions?: { code?: unknown } }>
  }
  const normalize = (value: unknown): string | null =>
    typeof value === 'string' ? value : typeof value === 'number' ? String(value) : null

  // ContentPublishError carries a semantic `code`; GraphQLRequestError carries
  // the numeric `errors[].extensions.code`; a raw GraphQL error object may carry
  // `extensions.code` directly.
  return (
    normalize(candidate.code) ??
    normalize(candidate.extensions?.code) ??
    normalize(candidate.errors?.[0]?.extensions?.code) ??
    null
  )
}

/** Maps any transport error (publisher code or GraphQL extensions.code) to an intent outcome. */
export const classifyCmdIntentError = (error: unknown): TCmdIntentClassification => {
  const raw = readCmdIntentErrorCode(error)
  if (raw === COMMAND_ACCOUNT_MISMATCH)
    return { outcome: 'recoverable', reason: 'command_resolution_pending' }
  const code = raw ? (NUMERIC_CODE_REASON[raw] ?? raw) : null
  if (code && RECOVERABLE_CODES.has(code)) {
    return { outcome: 'recoverable', reason: code as TCmdIntentRecoverableReason }
  }
  if (code && TERMINAL_CODES.has(code)) {
    return { outcome: 'terminal', reason: code as TCmdIntentReason }
  }
  // A failed request with no domain code is retryable by default.
  return { outcome: 'recoverable', reason: 'transport_unknown' }
}

/** Whether a thrown error should leave the optimistic row in place for a later retry. */
export const isRecoverableCmdIntentError = (error: unknown): boolean =>
  classifyCmdIntentError(error).outcome === 'recoverable'

export type TCmdIntentOptions = {
  repository?: TCmdIntentRepository
  now?: () => number
  createId?: () => string
  signal?: AbortSignal
}

/** Operations where a newer save of the same target replaces the older intent. */
const SUPERSEDING_OPERATIONS: ReadonlySet<string> = new Set([
  'dashboard.update_section',
  'dashboard.save_custom_theme_preset',
  'dashboard.select_theme_preset',
  'tags.reindex_across_groups',
])

/** The Dashboard field key a persisted intent writes, when it carries one. */
const dashboardFieldOf = (input: unknown): string | undefined => {
  const field = (input as { field?: unknown } | null | undefined)?.field
  return typeof field === 'string' ? field : undefined
}

/** GraphQL variables an intent writes, excluding the shared community selector. */
const dashboardWriteKeysOf = (input: unknown): string[] | undefined => {
  const params = (input as { params?: unknown } | null | undefined)?.params
  if (!params || typeof params !== 'object' || Array.isArray(params)) return undefined
  return Object.keys(params as Record<string, unknown>).filter((key) => key !== 'community')
}

const tagIdsOf = (input: unknown): string[] | undefined => {
  const tags = (input as { tags?: unknown } | null | undefined)?.tags
  if (!Array.isArray(tags)) return undefined
  return tags.map((tag) => String((tag as { id?: unknown } | null | undefined)?.id))
}

/**
 * What a newer save of this intent covers. Coverage is compared by written
 * variables, not by field key alone: base-info sub-tabs share one field but
 * write disjoint variables.
 */
const supersedeScopeOf = (intent: TCmdIntent): TCmdIntentWriteScope | null => {
  switch (intent.operation) {
    case 'dashboard.update_section':
      return {
        operations: [intent.operation],
        targetKey: intent.targetKey,
        field: dashboardFieldOf(intent.input),
        writeKeys: dashboardWriteKeysOf(intent.input),
      }
    case 'dashboard.save_custom_theme_preset':
      // Saving custom colors writes `custom_theme_preset`; selecting a preset
      // only switches the active choice. They are independent writes and must
      // replay in order (save first, then select), never supersede each other.
      return {
        operations: ['dashboard.save_custom_theme_preset'],
        targetKey: intent.targetKey,
      }
    case 'dashboard.select_theme_preset':
      return {
        operations: ['dashboard.select_theme_preset'],
        targetKey: intent.targetKey,
      }
    case 'tags.reindex_across_groups':
      return {
        operations: [intent.operation],
        targetKey: intent.targetKey,
        tagIds: tagIdsOf(intent.input),
      }
    default:
      return null
  }
}

type TCmdIntentChangeListener = () => void

const changeListeners = new Set<TCmdIntentChangeListener>()

/** Subscribes to local intent changes (create, success, failure) for UI refresh. */
export const subscribeCmdIntentChanges = (listener: TCmdIntentChangeListener): (() => void) => {
  changeListeners.add(listener)
  return () => {
    changeListeners.delete(listener)
  }
}

const notifyCmdIntentChange = (): void => {
  for (const listener of changeListeners) listener()
}

/** Wall-clock time when the earliest live `sending` lease expires, if any. */
export const nextCmdIntentLeaseExpiry = async (
  accountScope: string,
  options: TCmdIntentOptions = {},
): Promise<number | null> => {
  const { repository, now } = resolveOptions(options)
  const intents = await repository.listByAccountScope(accountScope)
  const deadlines = intents
    .filter((intent) => intent.status === 'sending' && intent.attemptedAt !== null)
    .map((intent) => (intent.attemptedAt as number) + CMD_INTENT_LEASE_MS)
    .filter((deadline) => deadline > now())
    .sort((left, right) => left - right)

  return deadlines[0] ?? null
}

const resolveOptions = (options: TCmdIntentOptions) => ({
  repository: options.repository || cmdIntentRepository,
  now: options.now || Date.now,
  // Lease attempt ids come from the same sanctioned entry point as command ids.
  createId: options.createId || (() => createCommandHandle({}).commandId),
})

const withinRetryWindow = (intent: TCmdIntent, now: number): boolean => {
  // The 24h window starts at the first send, not at creation: a command that
  // was persisted but never sent stays manually sendable indefinitely.
  if (intent.firstAttemptAt === null) return true
  return now - intent.firstAttemptAt < CMD_INTENT_RETRY_WINDOW_MS
}

/**
 * The status an intent parks into after a failure. Recoverable errors and
 * reconcile-only terminal errors keep `unknown` (待核对); entry-validation or
 * permission rejections become `rejected` only when no earlier attempt was left
 * `unknown` (a later in-entry rejection cannot prove an earlier attempt did not
 * commit).
 */
const parkedStatus = (intent: TCmdIntent | null, reason: TCmdIntentReason): TCmdIntentStatus => {
  if (RECOVERABLE_CODES.has(reason) || RECONCILE_CODES.has(reason)) return 'unknown'
  // A rejection only proves non-commit for a first attempt. If the record
  // already carries a reason, an earlier attempt's outcome is still unknown
  // (including one taken over after a crash), so a later permission or
  // validation rejection cannot rule it out: keep it parked as `unknown`.
  if (intent?.reason) return 'unknown'
  return 'rejected'
}

/** Whether an intent may still be retried with its original commandId. */
export const isCmdIntentRetryable = (intent: TCmdIntent, now = Date.now()): boolean => {
  if (intent.status === 'rejected' || intent.status === 'superseded' || intent.expiredAt !== null)
    return false
  if (intent.reason && !RECOVERABLE_CODES.has(intent.reason)) return false
  return withinRetryWindow(intent, now)
}

/**
 * Persists a pending intent, reusing any existing record for the same commandId
 * so a retry never clobbers a prior `unknown`/`sending` status. Returns the
 * existing record when present, otherwise the newly created one (null when
 * IndexedDB is unavailable).
 */
export const createCmdIntent = async (
  input: TCmdIntentCreateInput,
  options: TCmdIntentOptions = {},
): Promise<TCmdIntent | null> => {
  const { repository, now } = resolveOptions(options)
  const commandId = input.commandId || createCommandHandle({}).commandId
  const existing = await repository.get(commandId)
  if (existing) return existing
  const intent: TCmdIntent = {
    commandId,
    accountScope: input.accountScope,
    operation: input.operation,
    targetKey: input.targetKey,
    target: input.target,
    input: input.input,
    schemaVersion: CMD_INTENT_SCHEMA_VERSION,
    status: 'pending',
    createdAt: now(),
    firstAttemptAt: null,
    attemptId: null,
    attemptedAt: null,
    expiredAt: null,
    reason: null,
  }
  const scope = SUPERSEDING_OPERATIONS.has(intent.operation) ? supersedeScopeOf(intent) : null
  // Persist and supersede in one transaction so two concurrent saves cannot
  // both supersede each other (which would leave neither sendable).
  const persisted = scope
    ? await repository.putSuperseding(intent, scope)
    : await repository.put(intent)
  if (!persisted) return null
  notifyCmdIntentChange()
  return intent
}

const releaseUnsentAttempt = async (
  repository: TCmdIntentRepository,
  previous: TCmdIntent,
  attemptId: string,
): Promise<void> => {
  const { status, attemptedAt, firstAttemptAt } = previous
  const updated = await repository.failAttempt(
    previous.commandId,
    previous.accountScope,
    attemptId,
    {
      // Taking over a stale lease does not prove the earlier attempt went unsent.
      status: status === 'sending' ? 'unknown' : status,
      firstAttemptAt,
      attemptedAt,
    },
  )
  if (updated) notifyCmdIntentChange()
}

/** Marks one intent `sending` with a fresh attempt identity, enforcing the retry window. */
export const markCmdIntentSending = async (
  commandId: string,
  accountScope: string,
  options: TCmdIntentOptions = {},
): Promise<TCmdIntent | null> => {
  const { repository, now, createId } = resolveOptions(options)
  options.signal?.throwIfAborted()
  const attemptedAt = now()
  const existing = await repository.get(commandId)
  if (!existing || existing.accountScope !== accountScope) return null
  if (!withinRetryWindow(existing, attemptedAt)) {
    await repository.patch(commandId, {
      status: 'unknown',
      reason: 'command_result_expired',
      expiredAt: attemptedAt,
    })
    return null
  }
  const attemptId = createId()
  const claim = await repository.claimSending(
    commandId,
    accountScope,
    attemptId,
    attemptedAt,
    existing.firstAttemptAt ?? attemptedAt,
    CMD_INTENT_LEASE_MS,
  )
  if (claim.outcome !== 'leased') return null
  if (options.signal?.aborted) {
    await releaseUnsentAttempt(repository, claim.previous, attemptId)
    options.signal.throwIfAborted()
  }
  return claim.intent
}

/** Classifies a transport failure and records the resulting intent status. */
export const failCmdIntent = async (
  commandId: string,
  accountScope: string,
  attemptId: string | null,
  error: unknown,
  options: TCmdIntentOptions = {},
): Promise<TCmdIntentClassification | null> => {
  const { repository } = resolveOptions(options)
  const classification = classifyCmdIntentError(error)
  if (attemptId === null) return classification
  const intent = await repository.get(commandId)
  if (!intent || intent.accountScope !== accountScope) return null
  const updated = await repository.failAttempt(commandId, accountScope, attemptId, {
    status: parkedStatus(intent, classification.reason),
    reason: classification.reason,
  })
  if (updated) notifyCmdIntentChange()
  return updated ? classification : null
}

/** Removes an intent after a confirmed reconcile (best effort). */
export const removeCmdIntent = async (
  commandId: string,
  options: TCmdIntentOptions = {},
): Promise<void> => {
  const { repository } = resolveOptions(options)
  await repository.remove(commandId)
  notifyCmdIntentChange()
}

/**
 * Flips stale in-flight `sending` intents to `unknown`, then returns the
 * account's recoverable intents: `unknown` ones whose result was lost and
 * `pending` ones that were never sent (a crash between persist and send).
 */
export const recoverAccountIntents = async (
  accountScope: string,
  options: TCmdIntentOptions = {},
): Promise<TCmdIntent[]> => {
  const { repository, now } = resolveOptions(options)
  await repository.recoverSending(accountScope, now(), CMD_INTENT_LEASE_MS)
  const intents = await repository.listByAccountScope(accountScope)
  return intents.filter(({ status }) => status === 'unknown' || status === 'pending')
}

export type TCmdIntentExecutor<TResult> = (intent: TCmdIntent) => Promise<TResult>

const UNSETTLED_STATUSES: ReadonlySet<TCmdIntentStatus> = new Set(['pending', 'unknown', 'sending'])

/** A save that may still reach the server: pending, in flight, or still retryable. */
const stillMayLand = (intent: TCmdIntent, nowMs: number): boolean =>
  UNSETTLED_STATUSES.has(intent.status) && isCmdIntentRetryable(intent, nowMs)

/**
 * A theme selection depends on an earlier custom-palette save in the same
 * community: the save also activates the custom preset, so replaying the
 * selection first would let the palette write switch the active theme back.
 * While the save may still land, the selection is persisted but not sent.
 * A save parked as reconcile-only will never run again, so it must not wedge
 * the selection behind an unconfirmable predecessor.
 */
const themeSavePredecessor = (
  intents: readonly TCmdIntent[],
  intent: TCmdIntent,
  nowMs: number,
): TCmdIntent | null => {
  if (intent.operation !== 'dashboard.select_theme_preset') return null
  return (
    intents.find(
      (other) =>
        other.commandId !== intent.commandId &&
        other.operation === 'dashboard.save_custom_theme_preset' &&
        other.targetKey === intent.targetKey &&
        other.createdAt < intent.createdAt &&
        stillMayLand(other, nowMs),
    ) ?? null
  )
}

export type TCmdIntentSendResult<TResult> = { intent: TCmdIntent; result: TResult }

/**
 * Runs one full command attempt under a `sending` lease. On success the intent
 * is removed (the executor is responsible for any reconcile); on failure the
 * intent is parked as `unknown` or `rejected` and the error is rethrown.
 * Use this when there is no separate optimistic-reconcile phase outside the
 * executor; for optimistic comment create/reply, use the granular primitives
 * instead so removal happens only after `reconcile`.
 */
export const sendCmdIntent = async <TResult>(
  commandId: string,
  accountScope: string,
  executor: TCmdIntentExecutor<TResult>,
  options: TCmdIntentOptions = {},
): Promise<TCmdIntentSendResult<TResult>> => {
  const { repository, now, createId } = resolveOptions(options)
  options.signal?.throwIfAborted()
  const intent = await repository.get(commandId)
  if (!intent || intent.accountScope !== accountScope) {
    throw new Error(`cmdIntent: unknown command "${commandId}" for account ${accountScope}`)
  }
  if (!isCmdIntentRetryable(intent, now())) {
    // Reconcile-only / rejected commands must never be re-sent (P2).
    if (intent.reason && !RECOVERABLE_CODES.has(intent.reason)) {
      throw cmdIntentError(intent.reason, { commandId })
    }
    await repository.patch(commandId, {
      status: 'unknown',
      reason: 'command_result_expired',
      expiredAt: now(),
    })
    throw cmdIntentError('command_result_expired', { commandId })
  }

  // Same-community theme pair: hold a selection until the earlier palette save
  // is confirmed. Persisting it is fine; sending it early is what regresses the
  // active theme when the save lands later.
  const predecessor = themeSavePredecessor(
    await repository.listByAccountScope(accountScope),
    intent,
    now(),
  )
  if (predecessor) {
    throw cmdIntentError('command_resolution_pending', {
      commandId,
      blockedBy: predecessor.commandId,
    })
  }

  const attemptId = createId()
  const attemptedAt = now()
  const claim = await repository.claimSending(
    commandId,
    accountScope,
    attemptId,
    attemptedAt,
    intent.firstAttemptAt ?? attemptedAt,
    CMD_INTENT_LEASE_MS,
  )
  if (claim.outcome !== 'leased') {
    // A sibling tab owns the lease, a newer save superseded this command, or
    // the record is gone/wrong-account. Never hand a stale record to executor.
    const reason =
      claim.outcome === 'lease_held'
        ? 'command_resolution_pending'
        : claim.outcome === 'not_sendable'
          ? 'superseded'
          : 'command_result_expired'
    throw cmdIntentError(reason, { commandId, outcome: claim.outcome })
  }
  const leased = claim.intent
  if (options.signal?.aborted) {
    await releaseUnsentAttempt(repository, claim.previous, attemptId)
    options.signal.throwIfAborted()
  }

  try {
    const result = await executor(leased)
    // A late success only finishes its own attempt. It must not supersede other
    // records: a newer save created while this attempt was in flight is still
    // sendable, and the newer create already superseded this attempt if needed.
    await repository.removeAttempt(commandId, accountScope, attemptId)
    notifyCmdIntentChange()
    return { intent: leased, result }
  } catch (error) {
    if (readCmdIntentErrorCode(error) === COMMAND_ACCOUNT_MISMATCH) {
      await releaseUnsentAttempt(repository, claim.previous, attemptId)
      throw error
    }
    const classification = classifyCmdIntentError(error)
    const updated = await repository.failAttempt(commandId, accountScope, attemptId, {
      status: parkedStatus(leased, classification.reason),
      reason: classification.reason,
    })
    // Refresh subscribers even when a supersede already owns the record, so a
    // failure never leaves the notice stale.
    if (updated) notifyCmdIntentChange()
    throw error
  }
}

/** Re-sends an `unknown` intent's original input, guarded by the retry window. */
export const retryCmdIntent = <TResult>(
  commandId: string,
  accountScope: string,
  executor: TCmdIntentExecutor<TResult>,
  options: TCmdIntentOptions = {},
): Promise<TCmdIntentSendResult<TResult>> =>
  sendCmdIntent(commandId, accountScope, executor, options)

/**
 * One-shot entry for direct GraphQL mutations that have no separate
 * optimistic-reconcile phase (Dashboard fields, theme preset, tag reindex).
 * Persists an intent keyed by target and input, then runs the executor under a
 * `sending` lease with the persisted commandId, so a retry reuses the same
 * server identity. The executor receives the persisted intent (not just the
 * commandId) so a retry can rebuild the request from the original input.
 *
 * Fails (rather than silently sending an untracked id) when IndexedDB is
 * unavailable, so a lost response can never turn into a duplicate write.
 */
export const runCmdIntent = async <TResult>(args: {
  accountScope: string
  operation: string
  targetKey: string
  target: unknown
  input: unknown
  commandId?: string
  executor: TCmdIntentExecutor<TResult>
  signal?: AbortSignal
}): Promise<TResult> => {
  args.signal?.throwIfAborted()
  const intent = await createCmdIntent({
    accountScope: args.accountScope,
    operation: args.operation,
    targetKey: args.targetKey,
    target: args.target,
    input: args.input,
    commandId: args.commandId,
  })
  if (!intent) {
    throw cmdIntentError('storage_unavailable', {
      accountScope: args.accountScope,
      operation: args.operation,
      targetKey: args.targetKey,
    })
  }
  const sent = await sendCmdIntent(intent.commandId, args.accountScope, args.executor, {
    signal: args.signal,
  })
  return sent.result
}

/** Builds a domain-coded error the classifier understands (reads `error.code`). */
export const cmdIntentError = (code: string, details: unknown): Error => {
  const error = new Error(`cmdIntent: ${code}`) as Error & { code: string; details: unknown }
  error.code = code
  error.details = details
  return error
}
