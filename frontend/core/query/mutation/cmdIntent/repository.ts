import {
  CMD_INTENT_INDEX,
  CMD_INTENT_STORE,
  openCmdIntentDatabase,
  requestResult,
  transactionDone,
} from './database'
import { CMD_INTENT_SCHEMA_VERSION, type TCmdIntent, type TCmdIntentStatus } from './types'

export type TCmdIntentAvailability = { available: true } | { available: false; reason: string }

export type TCmdIntentRepositoryOptions = {
  databaseName?: string
}

const quotaError = (error: unknown): boolean =>
  error instanceof DOMException && error.name === 'QuotaExceededError'

const unavailable = (error: unknown): TCmdIntentAvailability => ({
  available: false,
  reason: quotaError(error) ? 'quota' : 'storage-error',
})

/** Write scope a newer intent covers; older intents inside it become `superseded`. */
export type TCmdIntentWriteScope = {
  /**
   * Operations that write the same surface and may supersede each other. Theme
   * save and select are intentionally separate scopes: they are independent
   * writes that must replay in creation order, never cancel each other.
   */
  operations: readonly string[]
  targetKey: string
  /** Dashboard section key; older intents with a different field are independent. */
  field?: string
  /** Dashboard GraphQL variables written; an older subset is covered, a superset is not. */
  writeKeys?: readonly string[]
  /** Tag ids written by a reorder; an older subset is covered, a different set is not. */
  tagIds?: readonly string[]
}

const fieldOf = (input: unknown): string | undefined => {
  const field = (input as { field?: unknown } | null | undefined)?.field
  return typeof field === 'string' ? field : undefined
}

const paramsOf = (input: unknown): Record<string, unknown> | null => {
  const params = (input as { params?: unknown } | null | undefined)?.params
  return params && typeof params === 'object' && !Array.isArray(params)
    ? (params as Record<string, unknown>)
    : null
}

/** Writable Dashboard variables, excluding the community selector they all share. */
const writeKeysOf = (input: unknown): string[] | undefined => {
  const params = paramsOf(input)
  return params ? Object.keys(params).filter((key) => key !== 'community') : undefined
}

const tagIdsOf = (input: unknown): string[] | undefined => {
  const tags = (input as { tags?: unknown } | null | undefined)?.tags
  if (!Array.isArray(tags)) return undefined
  return tags.map((tag) => String((tag as { id?: unknown } | null | undefined)?.id))
}

const isSubset = (older: readonly string[], newer: readonly string[]): boolean =>
  older.every((item) => newer.includes(item))

/**
 * Whether `older` writes only what `scope` writes again. Field equality alone is
 * not enough: base-info sub-tabs share one field key but write disjoint
 * variables, so a newer LOGOS save must not drop an unsent BASIC title edit.
 */
const isCovered = (older: TCmdIntent, scope: TCmdIntentWriteScope): boolean => {
  if (!scope.operations.includes(older.operation)) return false
  if (older.targetKey !== scope.targetKey) return false

  const olderField = fieldOf(older.input)
  if (olderField !== undefined || scope.field !== undefined) {
    if (olderField !== scope.field) return false
  }

  if (scope.writeKeys) {
    const olderKeys = writeKeysOf(older.input)
    if (olderKeys && !isSubset(olderKeys, scope.writeKeys)) return false
  }

  if (scope.tagIds) {
    const olderIds = tagIdsOf(older.input)
    if (olderIds && !isSubset(olderIds, scope.tagIds)) return false
  }

  return true
}

/** Rewrites covered pending/unknown/sending rows as `superseded` in one transaction. */
const markCovered = (
  store: IDBObjectStore,
  rows: TCmdIntent[],
  keepCommandId: string,
  scope: TCmdIntentWriteScope,
): number => {
  let superseded = 0
  for (const intent of rows) {
    if (intent.commandId === keepCommandId) continue
    if (intent.schemaVersion !== CMD_INTENT_SCHEMA_VERSION) continue
    if (intent.status !== 'pending' && intent.status !== 'unknown' && intent.status !== 'sending') {
      continue
    }
    if (!isCovered(intent, scope)) continue
    store.put({
      ...intent,
      status: 'superseded' as const,
      attemptId: null,
      reason: 'superseded' as const,
    })
    superseded += 1
  }
  return superseded
}

/** Creates an IndexedDB-backed ledger of command intents awaiting retry or reconcile. */
export const createCmdIntentRepository = (options: TCmdIntentRepositoryOptions = {}) => {
  let availability: TCmdIntentAvailability = { available: true }

  const database = () => openCmdIntentDatabase(options.databaseName)

  /** Reads one intent by its command identity. */
  const get = async (commandId: string): Promise<TCmdIntent | null> => {
    const db = await database()
    if (!db) {
      availability = { available: false, reason: 'unsupported' }
      return null
    }
    try {
      const transaction = db.transaction(CMD_INTENT_STORE, 'readonly')
      const intent = (await requestResult(
        transaction.objectStore(CMD_INTENT_STORE).get(commandId),
      )) as TCmdIntent | undefined
      return intent && intent.schemaVersion === CMD_INTENT_SCHEMA_VERSION ? intent : null
    } finally {
      db.close()
    }
  }

  /** Upserts one intent. */
  const put = async (intent: TCmdIntent): Promise<boolean> => {
    const db = await database()
    if (!db) {
      availability = { available: false, reason: 'unsupported' }
      return false
    }
    try {
      const transaction = db.transaction(CMD_INTENT_STORE, 'readwrite')
      transaction.objectStore(CMD_INTENT_STORE).put(intent)
      await transactionDone(transaction)
      availability = { available: true }
      return true
    } catch (error) {
      availability = unavailable(error)
      return false
    } finally {
      db.close()
    }
  }

  /** Applies a bounded status transition, returning the updated record. */
  const patch = async (
    commandId: string,
    update: Partial<
      Pick<
        TCmdIntent,
        'status' | 'reason' | 'firstAttemptAt' | 'attemptId' | 'attemptedAt' | 'expiredAt'
      >
    >,
  ): Promise<TCmdIntent | null> => {
    const db = await database()
    if (!db) {
      availability = { available: false, reason: 'unsupported' }
      return null
    }
    try {
      const transaction = db.transaction(CMD_INTENT_STORE, 'readwrite')
      const store = transaction.objectStore(CMD_INTENT_STORE)
      const current = (await requestResult(store.get(commandId))) as TCmdIntent | undefined
      if (!current || current.schemaVersion !== CMD_INTENT_SCHEMA_VERSION) return null
      const next: TCmdIntent = { ...current, ...update }
      store.put(next)
      await transactionDone(transaction)
      return next
    } catch (error) {
      availability = unavailable(error)
      return null
    } finally {
      db.close()
    }
  }

  /** Removes one intent after a confirmed reconcile. */
  const remove = async (commandId: string): Promise<void> => {
    const db = await database()
    if (!db) return
    try {
      const transaction = db.transaction(CMD_INTENT_STORE, 'readwrite')
      transaction.objectStore(CMD_INTENT_STORE).delete(commandId)
      await transactionDone(transaction)
    } catch {
      // Best-effort cleanup must not fail the confirmed command.
    } finally {
      db.close()
    }
  }

  /** Lists every intent owned by one account, newest first. */
  const listByAccountScope = async (accountScope: string): Promise<TCmdIntent[]> => {
    const db = await database()
    if (!db) return []
    try {
      const transaction = db.transaction(CMD_INTENT_STORE, 'readonly')
      const index = transaction.objectStore(CMD_INTENT_STORE).index(CMD_INTENT_INDEX.ACCOUNT_STATUS)
      const rows = (await requestResult(
        index.getAll(IDBKeyRange.bound([accountScope, ''], [accountScope, '\uffff'])),
      )) as TCmdIntent[]
      return rows
        .filter(({ schemaVersion }) => schemaVersion === CMD_INTENT_SCHEMA_VERSION)
        .sort((left, right) => right.createdAt - left.createdAt)
    } finally {
      db.close()
    }
  }

  /**
   * Persists one intent and marks every older intent it covers as `superseded`
   * **inside the same read-write transaction**. Two concurrent saves of the same
   * target are ordered by the transaction queue: whichever commits first is
   * superseded by the other, so exactly one stays sendable (never zero).
   */
  const putSuperseding = async (
    intent: TCmdIntent,
    scope: TCmdIntentWriteScope,
  ): Promise<boolean> => {
    const db = await database()
    if (!db) {
      availability = { available: false, reason: 'unsupported' }
      return false
    }
    try {
      const transaction = db.transaction(CMD_INTENT_STORE, 'readwrite')
      const store = transaction.objectStore(CMD_INTENT_STORE)
      store.put(intent)
      const rows = (await requestResult(
        store
          .index(CMD_INTENT_INDEX.ACCOUNT_STATUS)
          .getAll(IDBKeyRange.bound([intent.accountScope, ''], [intent.accountScope, '\uffff'])),
      )) as TCmdIntent[]
      markCovered(store, rows, intent.commandId, scope)
      await transactionDone(transaction)
      availability = { available: true }
      return true
    } catch (error) {
      availability = unavailable(error)
      return false
    } finally {
      db.close()
    }
  }

  /** Deletes every intent owned by one account through the account index. */
  const clearAccount = async (accountScope: string): Promise<void> => {
    const db = await database()
    if (!db) return
    try {
      const transaction = db.transaction(CMD_INTENT_STORE, 'readwrite')
      const index = transaction.objectStore(CMD_INTENT_STORE).index(CMD_INTENT_INDEX.ACCOUNT_STATUS)
      const keys = await requestResult(
        index.getAllKeys(IDBKeyRange.bound([accountScope, ''], [accountScope, '\uffff'])),
      )
      const store = transaction.objectStore(CMD_INTENT_STORE)
      for (const key of keys) store.delete(key)
      await transactionDone(transaction)
    } catch {
      // Sign-out cleanup is best effort.
    } finally {
      db.close()
    }
  }

  /**
   * Reclaims in-flight `sending` intents whose lease expired (e.g. a crashed
   * tab), leaving a sibling tab's still-active lease untouched.
   */
  const recoverSending = async (
    accountScope: string,
    now: number,
    leaseMs: number,
  ): Promise<void> => {
    const db = await database()
    if (!db) return
    try {
      const transaction = db.transaction(CMD_INTENT_STORE, 'readwrite')
      const store = transaction.objectStore(CMD_INTENT_STORE)
      const index = store.index(CMD_INTENT_INDEX.ACCOUNT_STATUS)
      const sending = (await requestResult(
        index.getAll(IDBKeyRange.only([accountScope, 'sending' as TCmdIntentStatus])),
      )) as TCmdIntent[]
      for (const intent of sending) {
        if (intent.schemaVersion !== CMD_INTENT_SCHEMA_VERSION) continue
        // A sibling tab's unexpired lease must never be reclaimed.
        if (intent.attemptedAt !== null && now - intent.attemptedAt < leaseMs) continue
        // Keep any recorded reason: a takeover does not prove the earlier
        // attempt did not commit, so the reason must survive for classification.
        store.put({
          ...intent,
          status: 'unknown' as const,
          attemptId: null,
          reason: intent.reason ?? ('transport_unknown' as const),
        })
      }
      await transactionDone(transaction)
    } catch {
      // Recovery is best effort.
    } finally {
      db.close()
    }
  }

  /**
   * Atomically claims a `sending` lease in one read-write transaction, so a
   * claim is never split across `get`/`patch`. Refuses when another tab holds
   * an unexpired lease on the same command.
   */
  const claimSending = async (
    commandId: string,
    accountScope: string,
    attemptId: string,
    attemptedAt: number,
    firstAttemptAt: number,
    leaseMs: number,
  ): Promise<TCmdIntentClaim> => {
    const db = await database()
    if (!db) {
      availability = { available: false, reason: 'unsupported' }
      return { outcome: 'not_found' }
    }
    try {
      const transaction = db.transaction(CMD_INTENT_STORE, 'readwrite')
      const store = transaction.objectStore(CMD_INTENT_STORE)
      const current = (await requestResult(store.get(commandId))) as TCmdIntent | undefined
      if (!current || current.schemaVersion !== CMD_INTENT_SCHEMA_VERSION) {
        return { outcome: 'not_found' }
      }
      if (current.accountScope !== accountScope) return { outcome: 'wrong_account' }
      // A superseded or expired intent must never regain sendability, even when
      // the caller checked before a concurrent save superseded it.
      if (current.status === 'superseded' || current.expiredAt !== null) {
        return { outcome: 'not_sendable' }
      }
      if (
        current.status === 'sending' &&
        current.attemptId !== null &&
        current.attemptedAt !== null &&
        attemptedAt - current.attemptedAt < leaseMs
      ) {
        return { outcome: 'lease_held' }
      }
      const next: TCmdIntent = {
        ...current,
        status: 'sending',
        attemptId,
        attemptedAt,
        firstAttemptAt: current.firstAttemptAt ?? firstAttemptAt,
      }
      store.put(next)
      await transactionDone(transaction)
      availability = { available: true }
      return { outcome: 'leased', intent: next, previous: current }
    } catch (error) {
      availability = unavailable(error)
      return { outcome: 'not_found' }
    } finally {
      db.close()
    }
  }

  /**
   * Parks a failed attempt only when its `attemptId` still owns the record,
   * so a stale attempt's late failure cannot clobber a newer attempt's state.
   */
  const failAttempt = async (
    commandId: string,
    accountScope: string,
    attemptId: string,
    update: Partial<
      Pick<TCmdIntent, 'status' | 'reason' | 'expiredAt' | 'firstAttemptAt' | 'attemptedAt'>
    >,
  ): Promise<TCmdIntent | null> => {
    const db = await database()
    if (!db) {
      availability = { available: false, reason: 'unsupported' }
      return null
    }
    try {
      const transaction = db.transaction(CMD_INTENT_STORE, 'readwrite')
      const store = transaction.objectStore(CMD_INTENT_STORE)
      const current = (await requestResult(store.get(commandId))) as TCmdIntent | undefined
      if (!current || current.schemaVersion !== CMD_INTENT_SCHEMA_VERSION) return null
      if (current.accountScope !== accountScope || current.attemptId !== attemptId) return null
      // A newer confirmed save already replaced this command: a late failure
      // must not revive it into a retryable `unknown`.
      if (current.status === 'superseded') return null
      const next: TCmdIntent = { ...current, ...update, attemptId: null }
      store.put(next)
      await transactionDone(transaction)
      return next
    } catch (error) {
      availability = unavailable(error)
      return null
    } finally {
      db.close()
    }
  }

  /** Removes a succeeded intent only when its `attemptId` still owns the record. */
  const removeAttempt = async (
    commandId: string,
    accountScope: string,
    attemptId: string,
  ): Promise<boolean> => {
    const db = await database()
    if (!db) return false
    try {
      const transaction = db.transaction(CMD_INTENT_STORE, 'readwrite')
      const store = transaction.objectStore(CMD_INTENT_STORE)
      const current = (await requestResult(store.get(commandId))) as TCmdIntent | undefined
      if (!current || current.schemaVersion !== CMD_INTENT_SCHEMA_VERSION) return false
      if (current.accountScope !== accountScope || current.attemptId !== attemptId) return false
      store.delete(commandId)
      await transactionDone(transaction)
      return true
    } catch {
      return false
    } finally {
      db.close()
    }
  }

  return {
    claimSending,
    clearAccount,
    failAttempt,
    get,
    getAvailability: (): TCmdIntentAvailability => availability,
    listByAccountScope,
    patch,
    put,
    putSuperseding,
    recoverSending,
    remove,
    removeAttempt,
  }
}

export type TCmdIntentClaim =
  | { outcome: 'leased'; intent: TCmdIntent; previous: TCmdIntent }
  | { outcome: 'not_found' }
  | { outcome: 'wrong_account' }
  | { outcome: 'lease_held' }
  | { outcome: 'not_sendable' }

export type TCmdIntentRepository = ReturnType<typeof createCmdIntentRepository>

/** Shares one stateless repository facade while opening short-lived IndexedDB transactions per call. */
export const cmdIntentRepository = createCmdIntentRepository()
