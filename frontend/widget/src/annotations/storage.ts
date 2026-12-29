import type { Draft, DraftAttachment, DraftTarget } from './types'

const DB_NAME = 'groupher-widget-drafts'
const STORE = 'drafts'
const DB_VERSION = 2
const FILE_LIMIT = 10 * 1024 * 1024
const DRAFT_LIMIT = 30 * 1024 * 1024
const RETENTION = 7 * 24 * 60 * 60 * 1000
const TAB_KEY = 'groupher:widget:tab'

let openedDatabase: IDBDatabase | null = null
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
      const drafts = request.result.objectStoreNames.contains(STORE)
        ? request.transaction!.objectStore(STORE)
        : request.result.createObjectStore(STORE)
      drafts.createIndex('updatedAt', 'updatedAt')
    }
    request.onsuccess = () => {
      const db = request.result
      const tx = db.transaction(STORE, 'readwrite')
      const expired = tx
        .objectStore(STORE)
        .index('updatedAt')
        .openCursor(IDBKeyRange.upperBound(Date.now() - RETENTION))
      expired.onsuccess = () => {
        const cursor = expired.result
        if (!cursor) return
        cursor.delete()
        cursor.continue()
      }
      tx.oncomplete = () => {
        openedDatabase = db
        resolve(db)
      }
      tx.onabort = () => resolve(null)
    }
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
    category: 'idea',
    visibility: 'public',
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
  private userId: string
  private tab = newTabId()
  private readonly activeTab: Promise<string>

  private temporary = new Map<string, Draft>()
  private current: Draft
  private status: 'saved' | 'temporary' = 'saved'
  private timer: number | undefined
  private writeChain: Promise<void> = Promise.resolve()
  private undo: Draft['annotations'] | null = null
  private listeners = new Set<() => void>()

  constructor(widgetId: string, userId = 'unsigned') {
    this.widgetId = widgetId
    this.origin = window.location.origin
    this.userId = userId
    this.activeTab = activeTab ??= tabId()
    this.current = emptyDraft(
      { type: 'post', key: 'post:new', label: '新帖' },
      this.keyFor('post:new'),
    )
  }

  async restore(target: DraftTarget, partition?: string): Promise<Draft> {
    this.userId = partition ? this.partitionScope(partition) : 'unsigned'
    return this.open(target, true)
  }

  private partitionScope(partition: string): string {
    return partition.startsWith('user:') ? partition : `anonymous:${this.widgetId}:${partition}`
  }

  async bindSubmission(partition: string): Promise<void> {
    const scope = this.partitionScope(partition)
    if (this.userId === scope) return
    if (this.userId !== 'unsigned') throw new Error('投稿身份已更换，原草稿未发送。')
    await this.flush()
    const db = await openDatabase()
    if (!db || this.status !== 'saved') throw new Error('无法保存投稿草稿。')
    const draft = this.current
    const oldKey = draft.key
    const newKey = this.keyFor(draft.target.key, scope)
    const annotations = draft.annotations.map((item) => ({ ...item, draftId: newKey }))
    await new Promise<void>((resolve, reject) => {
      const tx = db.transaction(STORE, 'readwrite')
      const store = tx.objectStore(STORE)
      store.add({ ...draft, key: newKey, annotations }, newKey)
      store.delete(oldKey)
      tx.oncomplete = () => resolve()
      tx.onabort = () => reject(new Error('无法移交当前草稿，原记录已保留。'))
    })
    this.userId = scope
    draft.annotations = annotations
    draft.key = newKey
    this.rememberTarget(draft.target)
  }

  get postingPartition(): string | undefined {
    if (this.userId.startsWith('user:')) return this.userId
    const prefix = this.partitionScope('')
    return this.userId.startsWith(prefix) ? this.userId.slice(prefix.length) : undefined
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

  private keyFor(targetKey: string, scope = this.userId): string {
    return `groupher:widget:draft:${this.widgetId}|${this.origin}|${scope}|${this.tab}|${targetKey}`
  }

  private pointerKey(): string {
    return `groupher:widget:pointer:${this.widgetId}|${this.origin}|${this.userId}|${this.tab}`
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
        resolved = { type: 'comment', key: last as `comment:${string}`, label: '回复' }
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
    if (this.current.category === 'feature') this.current.category = 'idea'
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

  /** Start the last transaction before pagehide returns and the document is frozen. */
  flushOnPageHide(): void {
    if (!openedDatabase || this.timer === undefined) return
    window.clearTimeout(this.timer)
    this.timer = undefined
    try {
      const tx = openedDatabase.transaction(STORE, 'readwrite')
      tx.objectStore(STORE).put(this.current, this.keyFor(this.current.target.key))
      tx.commit()
    } catch {
      this.status = 'temporary'
    }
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
        this.temporary.set(key, snapshot)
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
      if (saved) this.temporary.delete(key)
      else this.temporary.set(key, snapshot)
      this.status = saved ? 'saved' : 'temporary'
      this.emit()
    })
    await this.writeChain
  }

  private async read(key: string): Promise<Draft | null> {
    const local = this.temporary.get(key)
    if (local && local.updatedAt > Date.now() - RETENTION) {
      this.status = 'temporary'
      return local
    }
    this.temporary.delete(key)
    const db = await openDatabase()
    if (!db) {
      this.status = 'temporary'
      return null
    }
    return new Promise((resolve) => {
      try {
        const tx = db.transaction(STORE, 'readwrite')
        const store = tx.objectStore(STORE)
        const request = store.get(key)
        let draft: Draft | null = null
        request.onsuccess = () => {
          const record = request.result as Draft | undefined
          if (!record) return
          if (record.updatedAt <= Date.now() - RETENTION) store.delete(key)
          else draft = record
        }
        tx.oncomplete = () => resolve(draft)
        tx.onabort = () => resolve(null)
      } catch {
        resolve(null)
      }
    })
  }

  fitsDraft(changes: Partial<Draft>): boolean {
    const draft = { ...this.current, ...changes, pendingPost: undefined }
    // The retry record is a transport snapshot of the same user content.
    const metadata = new Blob([JSON.stringify(draft)]).size
    return metadata + draft.attachments.reduce((sum, file) => sum + file.size, 0) <= DRAFT_LIMIT
  }

  removeAttachment(id: string): void {
    this.current.attachments = this.current.attachments.filter((item) => item.id !== id)
    this.touch()
  }

  addAttachments(files: FileList | File[]): DraftAttachment[] {
    const list = Array.from(files)
    if (list.some((file) => file.size > FILE_LIMIT)) {
      throw new Error('单个附件上限为 10 MiB，请缩小文件后重试。')
    }
    const added = list.map((file) => ({
      id: `att_${Date.now()}_${Math.random().toString(16).slice(2)}`,
      name: file.name,
      type: file.type || 'application/octet-stream',
      size: file.size,
      blob: file,
    }))
    const attachments = [...this.current.attachments, ...added]
    if (!this.fitsDraft({ attachments }))
      throw new Error('草稿容量上限为 30 MiB，请移除附件或缩小文件。')
    this.current.attachments = attachments
    this.touch()
    return added
  }

  async confirmPost(commandId: string): Promise<void> {
    const draft = this.current
    const pending = draft.pendingPost
    if (pending?.commandId !== commandId || !pending) return
    if (
      draft.body === pending.body &&
      draft.category === (pending.category === 'feature' ? 'idea' : pending.category) &&
      (draft.visibility ?? 'public') === (pending.visibility ?? 'public') &&
      JSON.stringify(draft.annotations) ===
        JSON.stringify((pending.marks ?? []).map((mark) => mark.item)) &&
      draft.attachments.length === (pending.files?.length ?? 0) &&
      draft.attachments.every(
        (file, i) =>
          pending.files?.[i]?.id === file.id && pending.files[i].visibility === file.visibility,
      )
    ) {
      this.current = emptyDraft(draft.target, draft.key)
      this.undo = null
    } else {
      delete draft.pendingPost
    }
    this.touch()
    await this.flush()
  }

  async clear(): Promise<void> {
    if (!this.current.annotations.length) return
    this.undo = this.current.annotations
    this.current.annotations = []
    this.touch()
    await this.flush()
  }

  async undoClear(): Promise<void> {
    if (!this.undo) return
    this.current.annotations = [...this.undo, ...this.current.annotations]
    this.undo = null
    this.touch()
    await this.flush()
  }
}
