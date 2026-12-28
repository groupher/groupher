// IndexedDB serializes the short state transitions across tabs. All network
// calls happen after commit so losing a response leaves its proof on disk.
type SessionState = {
  initialKey: string
  issuedAt: number
  secret: string
  sessionId?: string
  partitionKey?: string
  generation: number
  pending?: { rotationId: string; nextSecret: string }
}
type Receipt = {
  sessionId: string
  generation: number
  partitionKey: string
  accessToken: string
  captureEnvironment?: boolean
  urlQueryAllowlist?: string[]
  bodyLength: { min: number; max: number }
  expiresIn: number
}
type Access = {
  token: string
  partitionKey: string
  expires: number
  bodyLength: Receipt['bodyLength']
  captureEnvironment: boolean
  urlQueryAllowlist: string[]
}
const access = new Map<string, Access>()
let database: Promise<IDBDatabase> | undefined

function db(): Promise<IDBDatabase> {
  database ??= new Promise<IDBDatabase>((resolve, reject) => {
    const req = indexedDB.open('groupher-widget-posting', 1)
    req.onupgradeneeded = () => req.result.createObjectStore('sessions')
    req.onerror = () => reject(req.error)
    req.onsuccess = () => resolve(req.result)
  }).catch((error) => {
    database = undefined
    throw error
  })
  return database
}

function secret(): string {
  return btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(32))))
    .replaceAll('+', '-')
    .replaceAll('/', '_')
    .replaceAll('=', '')
}

async function change(scope: string, update: (state?: SessionState) => SessionState | undefined) {
  const conn = await db()
  return new Promise<SessionState | undefined>((resolve, reject) => {
    const tx = conn.transaction('sessions', 'readwrite')
    const store = tx.objectStore('sessions')
    const read = store.get(scope)
    let next: SessionState | undefined
    let failure: unknown
    read.onsuccess = () => {
      try {
        next = update(read.result)
      } catch (error) {
        failure = error
        tx.abort()
        return
      }
      if (next) store.put(next, scope)
      else store.delete(scope)
    }
    tx.oncomplete = () => resolve(next)
    tx.onabort = () => reject(failure ?? tx.error ?? new Error('无法保存投稿身份。'))
  })
}

function scopeFor(endpoint: URL) {
  const installation = endpoint.searchParams.get('widgetId')
  if (!installation) throw new Error('缺少 Widget 安装标识。')
  return new URL('/api/widgets/' + encodeURIComponent(installation) + '/session/', endpoint).href
}

type AccountReceipt = Pick<
  Receipt,
  'captureEnvironment' | 'urlQueryAllowlist' | 'bodyLength' | 'accessToken' | 'expiresIn'
> & { login: string }

async function widgetAccount(endpoint: URL, issue: boolean): Promise<AccountReceipt | undefined> {
  if (endpoint.origin !== location.origin) return
  const response = await fetch(new URL('account', scopeFor(endpoint)), {
    method: 'POST',
    credentials: 'same-origin',
    referrerPolicy: 'origin',
    redirect: 'error',
    cache: 'no-store',
    headers: { 'content-type': 'application/json', 'x-groupher-csrf': '1' },
    body: JSON.stringify({ issue }),
  })
  if (response.status === 204) return
  if (!response.ok) throw new Error('无法确认 Groupher 账号会话，请刷新后重试。')
  return response.json()
}

/** Reads the local credential binding without issuing or rotating a credential. */
export async function postingPartition(endpoint: URL): Promise<string | undefined> {
  const account = await widgetAccount(endpoint, false)
  if (account) return 'user:' + encodeURIComponent(account.login)
  const scope = scopeFor(endpoint)
  const conn = await db()
  return new Promise((resolve, reject) => {
    const read = conn.transaction('sessions').objectStore('sessions').get(scope)
    read.onsuccess = () => resolve((read.result as SessionState | undefined)?.partitionKey)
    read.onerror = () => reject(read.error)
  })
}

async function request(scope: string, action: string, payload: unknown) {
  const response = await fetch(new URL(action, scope), {
    method: 'POST',
    credentials: 'omit',
    referrerPolicy: 'origin',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(payload),
  })
  if (!response.ok) {
    throw new Error(
      response.status === 409 || response.status === 400
        ? '无法恢复当前投稿身份。请保留正文并重新建立身份。'
        : '投稿身份暂不可用，请稍后重试。',
    )
  }
  return response.json()
}

/** 在发送前确认投稿者分区，按需签发或续期访问凭据。 */
export async function postingAccess(endpoint: URL, expectedPartition?: string): Promise<Access> {
  const account = await widgetAccount(endpoint, true)
  if (account) {
    const partitionKey = 'user:' + encodeURIComponent(account.login)
    if (expectedPartition && expectedPartition !== partitionKey)
      throw new Error('投稿身份已更换，原投稿未重试。')
    return {
      partitionKey,
      token: account.accessToken,
      bodyLength: account.bodyLength,
      captureEnvironment: account.captureEnvironment === true,
      urlQueryAllowlist: account.urlQueryAllowlist ?? [],
      expires: Date.now() + account.expiresIn * 1000,
    }
  }
  if (expectedPartition?.startsWith('user:')) throw new Error('账号已退出，原投稿未重试。')
  return anonymousAccess(scopeFor(endpoint), expectedPartition)
}

async function anonymousAccess(scope: string, expectedPartition?: string): Promise<Access> {
  const state = await change(scope, (stored) => {
    if (expectedPartition && stored?.partitionKey !== expectedPartition)
      throw new Error('投稿身份已更换，原投稿未重试。')
    if (!stored)
      return {
        initialKey: secret(),
        issuedAt: Math.floor(Date.now() / 1000),
        secret: secret(),
        generation: 0,
      }
    const cached = access.get(scope)
    if (
      stored.sessionId &&
      !(cached && cached.partitionKey === stored.partitionKey && cached.expires > Date.now()) &&
      !stored.pending
    ) {
      return { ...stored, pending: { rotationId: crypto.randomUUID(), nextSecret: secret() } }
    }
    return stored
  })
  if (!state) throw new Error('无法保存投稿身份。')
  const cached = access.get(scope)
  if (cached && cached.partitionKey === state.partitionKey && cached.expires > Date.now())
    return cached
  const pending = state.pending
  const receipt: Receipt = pending
    ? await request(scope, 'rotate', {
        ...pending,
        secret: state.secret,
        generation: state.generation,
        sessionId: state.sessionId,
      })
    : await request(scope, 'issue', {
        initialKey: state.initialKey,
        issuedAt: state.issuedAt,
        secret: state.secret,
      })
  const committed = await change(scope, (latest) => {
    if (
      !latest ||
      latest.initialKey !== state.initialKey ||
      latest.generation !== state.generation ||
      latest.pending?.rotationId !== pending?.rotationId
    )
      return latest
    return {
      ...latest,
      secret: pending?.nextSecret ?? latest.secret,
      pending: undefined,
      generation: receipt.generation,
      sessionId: receipt.sessionId,
      partitionKey: receipt.partitionKey,
    }
  })
  if (
    !committed ||
    committed.partitionKey !== receipt.partitionKey ||
    committed.generation !== receipt.generation
  ) {
    throw new Error('投稿身份已变更，请重新确认。')
  }
  const result = {
    token: receipt.accessToken,
    bodyLength: receipt.bodyLength,
    captureEnvironment: receipt.captureEnvironment === true,
    urlQueryAllowlist: receipt.urlQueryAllowlist ?? [],
    partitionKey: receipt.partitionKey,
    expires: Date.now() + Math.max(0, receipt.expiresIn - 10) * 1000,
  }
  access.set(scope, result)
  return result
}

/** 撤销当前安装的匿名投稿凭据后清理本地身份。 */
export async function revokePostingAccess(endpoint: URL, expectedPartition: string) {
  const scope = scopeFor(endpoint)
  const state = await change(scope, (stored) => stored)
  if (!state) return
  if (state.partitionKey !== expectedPartition) throw new Error('投稿身份已变更。')
  if (state.pending || !state.sessionId) await anonymousAccess(scope, expectedPartition)
  const current = await change(scope, (stored) => stored)
  if (!current || current.initialKey !== state.initialKey) throw new Error('投稿身份已变更。')
  await request(scope, 'revoke', { sessionId: current.sessionId, secret: current.secret })
  await change(scope, (stored) => (stored?.initialKey === current.initialKey ? undefined : stored))
  access.delete(scope)
}
