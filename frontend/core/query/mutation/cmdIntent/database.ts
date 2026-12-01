export const CMD_INTENT_DATABASE_NAME = 'groupher-cmd-intents-v1'
export const CMD_INTENT_DATABASE_VERSION = 1

export const CMD_INTENT_STORE = 'cmdIntents' as const

export const CMD_INTENT_INDEX = {
  ACCOUNT_STATUS: 'accountStatus',
  ACCOUNT_TARGET: 'accountTarget',
} as const

/** Resolves with a single IndexedDB request's result, rejecting with its error. */
export const requestResult = <T>(request: IDBRequest<T>): Promise<T> =>
  new Promise<T>((resolve, reject) => {
    request.onsuccess = () => resolve(request.result)
    request.onerror = () => reject(request.error)
  })

/** Resolves when a transaction commits, rejecting when it fails or aborts. */
export const transactionDone = (transaction: IDBTransaction): Promise<void> =>
  new Promise<void>((resolve, reject) => {
    transaction.oncomplete = () => resolve()
    transaction.onerror = () => reject(transaction.error)
    transaction.onabort = () => reject(transaction.error)
  })

const upgrade = (database: IDBDatabase): void => {
  const store = database.createObjectStore(CMD_INTENT_STORE, { keyPath: 'commandId' })
  store.createIndex(CMD_INTENT_INDEX.ACCOUNT_STATUS, ['accountScope', 'status'])
  store.createIndex(CMD_INTENT_INDEX.ACCOUNT_TARGET, ['accountScope', 'targetKey'])
}

/**
 * Opens the browser-local command intent ledger, returning null when IndexedDB
 * is unavailable (privacy-restricted contexts). Each call returns a fresh
 * connection that callers close after their transaction.
 */
export const openCmdIntentDatabase = (
  databaseName = CMD_INTENT_DATABASE_NAME,
): Promise<IDBDatabase | null> =>
  new Promise((resolve) => {
    if (typeof indexedDB === 'undefined') {
      resolve(null)
      return
    }
    const request = indexedDB.open(databaseName, CMD_INTENT_DATABASE_VERSION)
    request.onupgradeneeded = () => upgrade(request.result)
    request.onsuccess = () => resolve(request.result)
    request.onerror = () => resolve(null)
    request.onblocked = () => resolve(null)
  })
