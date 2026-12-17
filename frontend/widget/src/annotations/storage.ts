import type { Draft, DraftAttachment, DraftTarget } from './types'

const DB_NAME = 'groupher-widget-drafts'
const STORE = 'drafts'
const DB_VERSION = 1
const TAB_KEY = 'groupher:widget:tab'

let database: Promise<IDBDatabase | null> | null = null

function openDatabase(): Promise<IDBDatabase | null> {
  if (database) return database
  database = new Promise((resolve) => {
    if (typeof indexedDB === 'undefined') {
      resolve(null)
      return
    }
    let request: IDBOpenDBRequest
    try {
      request = indexedDB.open(DB_NAME, DB_VERSION)
    } catch {
      resolve(null)
      return
    }
    request.onupgradeneeded = () => {
      if (!request.result.objectStoreNames.contains(STORE)) {
        request.result.createObjectStore(STORE)
      }
    }
    request.onsuccess = () => resolve(request.result)
    request.onerror = () => resolve(null)
    request.onblocked = () => resolve(null)
  })
  return database
}

let activeTab: Promise<string> | undefined

function newTabId(): string {
  return typeof crypto !== 'undefined' && 'randomUUID' in crypto
    ? crypto.randomUUID()
    : `${Date.now()}-${Math.random().toString(16).slice(2)}`
}

async function claimTab(id: string): Promise<boolean> {
  if (!navigator.locks) return true
  return new Promise((resolve, reject) => {
    void navigator.locks
      .request(`groupher-widget-draft:${id}`, { ifAvailable: true }, (lock) => {
        resolve(Boolean(lock))
        // The browser releases the lock when this document is discarded.
        if (lock) return new Promise<void>(() => {})
      })
      .catch(reject)
  })
}

async function tabId(): Promise<string> {
  try {
    const existing = sessionStorage.getItem(TAB_KEY)
    if (existing && (await claimTab(existing))) return existing
    const created = newTabId()
    await claimTab(created)
    sessionStorage.setItem(TAB_KEY, created)
    return created
  } catch {
    return newTabId()
  }
}

function emptyDraft(target: DraftTarget, key: string): Draft {
  return {
    version: 1,
    key,
    target,
    title: '',
    body: '',
    annotations: [],
    attachments: [],
    updatedAt: Date.now(),
  }
}

export class DraftStore {
  readonly widgetId: string
  readonly origin: string
  readonly userId: string
  private tab = newTabId()
  private readonly activeTab: Promise<string>

  private current: Draft
  private status: 'saved' | 'temporary' = 'saved'
  private timer: number | undefined
  private writeChain: Promise<void> = Promise.resolve()
  private undo: Draft | null = null
  private listeners = new Set<() => void>()

  constructor(widgetId: string, userId = 'mock-user') {
    this.widgetId = widgetId
    this.origin = window.location.origin
    this.userId = userId
    this.activeTab = activeTab ??= tabId()
    this.current = emptyDraft(
      { kind: 'post', key: 'post:new', label: '新帖' },
      this.keyFor('post:new'),
    )
  }

  get draft(): Draft {
    return this.current
  }

  get storageStatus(): 'saved' | 'temporary' {
    return this.status
  }

  get target(): DraftTarget {
    return this.current.target
  }

  subscribe(listener: () => void): () => void {
    this.listeners.add(listener)
    return () => this.listeners.delete(listener)
  }

  private emit(): void {
    for (const listener of this.listeners) listener()
  }

  private keyFor(targetKey: string): string {
    return `groupher:widget:draft:${this.widgetId}|${this.origin}|${this.userId}|${this.tab}|${targetKey}`
  }

  private pointerKey(): string {
    return `groupher:widget:pointer:${this.widgetId}|${this.origin}|${this.tab}`
  }

  lastTargetKey(): string | null {
    try {
      return sessionStorage.getItem(this.pointerKey())
    } catch {
      return null
    }
  }

  async open(target: DraftTarget, restoreLast = false): Promise<Draft> {
    this.tab = await this.activeTab
    let resolved = target
    if (restoreLast) {
      const last = this.lastTargetKey()
      if (last?.startsWith('comment:')) {
        resolved = { kind: 'comment', key: last as `comment:${string}`, label: '回复' }
      }
    }
    const key = this.keyFor(resolved.key)
    const stored = await this.read(key)
    // A pending capture belongs to the document that started it.
    for (const annotation of stored?.annotations ?? []) {
      if (annotation.screenshot.status === 'pending') {
        annotation.screenshot = { status: 'failed', error: '截图已中断，可重新编辑标注后保存。' }
      }
    }
    this.current = stored ?? emptyDraft(resolved, key)
    this.undo = null
    this.rememberTarget(resolved)
    this.emit()
    return this.current
  }

  private rememberTarget(target: DraftTarget): void {
    try {
      sessionStorage.setItem(this.pointerKey(), target.key)
    } catch {
      // Session storage is an optimization; the draft itself is still in IDB.
    }
  }

  /**
   * UI-local edits are synchronous; persistence is debounced but always
   * serialized so a slow IDB write cannot reorder two snapshots.
   */
  touch(): void {
    this.current.updatedAt = Date.now()
    this.emit()
    if (this.timer !== undefined) window.clearTimeout(this.timer)
    this.timer = window.setTimeout(() => {
      this.timer = undefined
      void this.persist()
    }, 120)
  }

  async flush(): Promise<void> {
    if (this.timer !== undefined) {
      window.clearTimeout(this.timer)
      this.timer = undefined
    }
    await this.persist()
  }

  async persist(): Promise<void> {
    const snapshot = structuredClone(this.current)
    const key = this.keyFor(snapshot.target.key)
    this.writeChain = this.writeChain.then(async () => {
      const db = await openDatabase()
      if (!db) {
        this.status = 'temporary'
        this.emit()
        return
      }
      const saved = await new Promise<boolean>((resolve) => {
        try {
          const tx = db.transaction(STORE, 'readwrite')
          tx.objectStore(STORE).put(snapshot, key)
          tx.oncomplete = () => resolve(true)
          tx.onerror = () => resolve(false)
          tx.onabort = () => resolve(false)
        } catch {
          resolve(false)
        }
      })
      this.status = saved ? 'saved' : 'temporary'
      this.emit()
    })
    await this.writeChain
  }

  private async read(key: string): Promise<Draft | null> {
    const db = await openDatabase()
    if (!db) {
      this.status = 'temporary'
      return null
    }
    return new Promise((resolve) => {
      try {
        const tx = db.transaction(STORE, 'readonly')
        const request = tx.objectStore(STORE).get(key)
        request.onsuccess = () => resolve((request.result as Draft | undefined) ?? null)
        request.onerror = () => resolve(null)
      } catch {
        resolve(null)
      }
    })
  }

  removeAttachment(id: string): void {
    this.current.attachments = this.current.attachments.filter((item) => item.id !== id)
    this.touch()
  }

  addAttachments(files: FileList | File[]): DraftAttachment[] {
    const list = Array.from(files)
    const added = list.map((file) => ({
      id: `att_${Date.now()}_${Math.random().toString(16).slice(2)}`,
      name: file.name,
      type: file.type || 'application/octet-stream',
      size: file.size,
      blob: file,
    }))
    this.current.attachments = [...this.current.attachments, ...added]
    this.touch()
    return added
  }

  async clear(): Promise<void> {
    this.undo = this.current
    this.current = emptyDraft(this.current.target, this.keyFor(this.current.target.key))
    this.emit()
    await this.remove(this.keyFor(this.current.target.key))
  }

  async undoClear(): Promise<void> {
    if (!this.undo) return
    this.current = this.undo
    this.undo = null
    this.emit()
    await this.persist()
  }

  private async remove(key: string): Promise<void> {
    const db = await openDatabase()
    if (!db) return
    await new Promise<void>((resolve) => {
      try {
        const tx = db.transaction(STORE, 'readwrite')
        tx.objectStore(STORE).delete(key)
        tx.oncomplete = () => resolve()
        tx.onerror = () => resolve()
      } catch {
        resolve()
      }
    })
  }
}
