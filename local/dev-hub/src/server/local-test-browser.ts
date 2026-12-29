/** Owns persistent, separate browser profiles for local synthetic identities. No HTTP listener. */
import { fork } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import {
  lstat,
  mkdir,
  readFile,
  readdir,
  readlink,
  realpath,
  rename,
  rm,
  writeFile,
} from 'node:fs/promises'
import { createRequire } from 'node:module'
import path from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'
import { fileURLToPath } from 'node:url'

import { verifyLocalTestViewer } from './local-test-viewer.ts'
import { REPO_ROOT } from './services.ts'
import { userDataRoot } from './storage-paths.ts'

type TOpen = {
  run: string
  alias: string
  community: string
  login: string
  headless: boolean
  app: 'workspace' | 'community'
  publicRoot?: string
}
export const USER_UI_ROLES = [
  'button',
  'link',
  'textbox',
  'checkbox',
  'radio',
  'combobox',
  'menuitem',
  'tab',
] as const
export type TUserUIRole = (typeof USER_UI_ROLES)[number]
export const USER_UI_VIEWPORTS = {
  desktop: { width: 1440, height: 1000 },
  tablet: { width: 768, height: 1024 },
  narrow: { width: 390, height: 844 },
} as const

export const USER_UI_KEYS = [
  'Enter',
  'Tab',
  'Escape',
  'ArrowDown',
  'ArrowUp',
  'ArrowLeft',
  'ArrowRight',
  'Backspace',
  'Delete',
  'Home',
  'End',
] as const
export type TUserUIKey = (typeof USER_UI_KEYS)[number]
export type TUserUIOperation =
  | { op: 'snapshot' }
  | { op: 'back' }
  | { op: 'forward' }
  | { op: 'viewport'; preset: 'desktop' | 'tablet' | 'narrow' }
  | { op: 'color-scheme'; scheme: 'light' | 'dark' }
  | { op: 'navigate'; path: string }
  | { op: 'click'; role: TUserUIRole; name: string }
  | { op: 'fill'; role: 'textbox' | 'combobox'; name: string; value: string }
  | { op: 'press'; key: TUserUIKey }
  | { op: 'assert-text'; text: string }
type TRequest = {
  id: string
  action: 'open' | 'close' | 'ui'
  user?: TOpen
  operation?: TUserUIOperation
}
export const userBrowserRoot = (repoRoot = REPO_ROOT) =>
  path.join(userDataRoot(repoRoot), 'browsers')
const root = userBrowserRoot()
const NAME = /^[a-z][a-z0-9-]{0,39}$/

/** 截图只写入当前仓库的 .playwright，身份沿用受管 profile 的校验规则。 */
export const userUIScreenshotPath = (run: string, alias: string, repoRoot = REPO_ROOT) => {
  if (!NAME.test(run) || !NAME.test(alias)) throw new Error('Invalid local browser identity.')
  return path.join(repoRoot, '.playwright', `local-test-${run}-${alias}-ui.png`)
}
const publicRoot = (value = 'groupher.localhost') => {
  if (!/^groupher(?:-[a-z0-9]+(?:-[a-z0-9]+)*)?\.localhost$/.test(value))
    throw new Error('Invalid local browser environment.')
  return value
}
const read = async (file: string) => {
  try {
    return JSON.parse(await readFile(file, 'utf8'))
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === 'ENOENT') return null
    throw error
  }
}
const write = async (file: string, value: unknown) => {
  const temporary = `${file}.${randomUUID()}.tmp`
  await writeFile(temporary, JSON.stringify(value), { mode: 0o600 })
  await rename(temporary, file)
}

const processAlive = (pid: unknown): boolean => {
  if (!Number.isSafeInteger(pid) || (pid as number) <= 0) return false
  try {
    process.kill(pid as number, 0)
    return true
  } catch (error) {
    return (error as NodeJS.ErrnoException).code !== 'ESRCH'
  }
}

/** Chromium's singleton lock identifies a browser that can outlive its worker. */
const browserProfileBusy = async (profile: string): Promise<boolean> => {
  const lock = path.join(profile, 'chrome', 'SingletonLock')
  let info
  try {
    info = await lstat(lock)
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === 'ENOENT') return false
    throw error
  }
  if (!info.isSymbolicLink()) return true
  const target = await readlink(lock).catch((error: NodeJS.ErrnoException) => {
    if (error.code === 'ENOENT') return null
    throw error
  })
  if (target === null) return false
  const match = target.match(/-(\d+)$/)
  return !match || Number(match[1]) <= 0 || processAlive(Number(match[1]))
}

/** Register a newly created run before opening any browser profiles. */
export const registerEphemeralBrowserRun = async (run: string, browserRoot = root) => {
  if (!NAME.test(run)) throw new Error('Invalid run.')
  await mkdir(browserRoot, { recursive: true, mode: 0o700 })
  const runRoot = path.join(browserRoot, run)
  await mkdir(runRoot, { mode: 0o700 })
  try {
    await writeFile(path.join(runRoot, 'ephemeral.json'), JSON.stringify({ pid: process.pid }), {
      flag: 'wx',
      mode: 0o600,
    })
  } catch (error) {
    await rm(runRoot, { recursive: true, force: true })
    throw error
  }
}

/** Reap only abandoned ephemeral runs whose owner and all browser workers have exited. */
export const cleanAbandonedBrowserRuns = async (browserRoot = root) => {
  const entries = await readdir(browserRoot, { withFileTypes: true }).catch((error) => {
    if (error.code === 'ENOENT') return []
    throw error
  })
  for (const entry of entries) {
    if (!entry.isDirectory() || !NAME.test(entry.name)) continue
    const runRoot = path.join(browserRoot, entry.name)
    const marker = await read(path.join(runRoot, 'ephemeral.json')).catch(() => null)
    if (!marker || !Number.isSafeInteger(marker.pid) || marker.pid <= 0 || processAlive(marker.pid))
      continue
    const aliases = await readdir(runRoot, { withFileTypes: true })
    let active = false
    for (const alias of aliases) {
      if (!alias.isDirectory() || !NAME.test(alias.name)) continue
      const state = await read(path.join(runRoot, alias.name, 'worker.json')).catch(() => undefined)
      if (
        !state ||
        (state.pid !== null &&
          (!Number.isSafeInteger(state.pid) || state.pid <= 0 || processAlive(state.pid))) ||
        (await browserProfileBusy(path.join(runRoot, alias.name)))
      ) {
        active = true
        break
      }
    }
    if (!active) await rm(runRoot, { recursive: true })
  }
}

const requestBrowser = async (profile: string, request: TRequest) => {
  await write(path.join(profile, 'request.json'), request)
  for (let i = 0; i < 240; i++) {
    const result = await read(path.join(profile, 'result.json'))
    if (result?.id === request.id) {
      if (result.error) throw new Error(result.error)
      return result.data
    }
    await delay(250)
  }
  throw new Error(
    'Browser did not become ready within 60 seconds. Inspect the local services and retry.',
  )
}

export const openUserBrowser = async (user: TOpen) => {
  if (![user.run, user.alias].every((v) => NAME.test(v)))
    throw new Error('Invalid browser profile identity.')
  const profile = path.join(root, user.run, user.alias)
  await mkdir(profile, { recursive: true, mode: 0o700 })
  const state = await read(path.join(profile, 'worker.json'))
  let alive = false
  if (state?.pid) {
    try {
      process.kill(state.pid, 0)
      alive = true
    } catch {}
  }
  if (!alive) {
    const env = Object.fromEntries(
      [
        'PATH',
        'HOME',
        'TMPDIR',
        'LANG',
        'DISPLAY',
        'XAUTHORITY',
        'SystemRoot',
        'XDG_DATA_HOME',
        'LOCALAPPDATA',
        'USERPROFILE',
      ].flatMap((key) => (process.env[key] ? [[key, process.env[key]!]] : [])),
    )
    const child = fork(
      fileURLToPath(import.meta.url),
      ['--worker', profile, user.headless ? 'headless' : 'headed'],
      {
        detached: true,
        stdio: ['ignore', 'ignore', 'ignore', 'ipc'],
        env,
      },
    )
    await new Promise<void>((resolve, reject) => {
      const timer = setTimeout(
        () =>
          reject(
            new Error('Local browser failed to start. Check that Chrome/Chromium is installed.'),
          ),
        30_000,
      )
      child.once('error', reject)
      child.once('exit', () => {
        clearTimeout(timer)
        reject(new Error('Local browser worker exited before startup.'))
      })
      child.once('message', (message: any) => {
        clearTimeout(timer)
        if (message.error) reject(new Error(message.error))
        else resolve()
      })
    })
    child.disconnect()
    child.unref()
  }
  return requestBrowser(profile, { id: randomUUID(), action: 'open', user })
}

const MONITOR_COMMON_KEYS = new Set([
  'view',
  'cursor',
  'findingId',
  'evidenceCursor',
  'recordId',
  'requestId',
  'anchor',
  'day',
  'recordTab',
  'recordParents',
  'evidenceScroll',
  'returnRecordId',
  'period',
  'findingSort',
  'findingStatus',
  'history',
])
const MONITOR_SOURCE_KEYS = {
  logs: new Set(['login', 'level', 'component']),
  mcp: new Set(['login', 'tool', 'result', 'failureStage']),
  api: new Set([
    'recordType',
    'detailRecordType',
    'recordTrail',
    'recordScroll',
    'recordFocusId',
    'login',
    'status',
    'executionStatus',
    'minDurationMs',
    'operationType',
    'stage',
    'action',
    'result',
    'reason',
  ]),
}
const uuidValue = (value: unknown) =>
  typeof value === 'string' && /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(value)
const boundedText = (value: unknown, limit = 128) =>
  typeof value === 'string' && value.length <= limit && !/[\u0000-\u001f]/.test(value)
const boundedNumber = (value: unknown, min: number, max: number) =>
  typeof value === 'number' && Number.isFinite(value) && value >= min && value <= max
const dayValue = (value: unknown) =>
  typeof value === 'string' &&
  /^\d{4}-\d{2}-\d{2}$/.test(value) &&
  Number.isFinite(Date.parse(`${value}T00:00:00Z`)) &&
  new Date(`${value}T00:00:00Z`).toISOString().slice(0, 10) === value
const timeValue = (value: unknown) =>
  typeof value === 'string' &&
  /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?Z$/.test(value) &&
  Number.isFinite(Date.parse(value)) &&
  new Date(value).toISOString().slice(0, 19) === value.slice(0, 19)
const wireValue = (value: string): unknown => {
  try {
    return JSON.parse(value)
  } catch {
    return value
  }
}
const recordValue = (value: unknown, source: keyof typeof MONITOR_SOURCE_KEYS) =>
  source === 'api' ? boundedText(value) && Boolean(value) : uuidValue(value)

const validMonitorField = (
  key: string,
  value: unknown,
  source: keyof typeof MONITOR_SOURCE_KEYS,
): boolean => {
  if (!MONITOR_COMMON_KEYS.has(key) && !MONITOR_SOURCE_KEYS[source].has(key)) return false
  if (key === 'view') return value === 'findings' || value === 'records'
  if (key === 'findingId') return uuidValue(value)
  if (['recordId', 'returnRecordId', 'recordFocusId'].includes(key))
    return recordValue(value, source)
  if (['cursor', 'evidenceCursor'].includes(key)) return boundedText(value, 2048)
  if (key === 'requestId') return boundedText(value)
  if (key === 'anchor') return timeValue(value)
  if (key === 'day') return dayValue(value)
  if (key === 'recordTab') return ['overview', 'raw', 'related'].includes(String(value))
  if (key === 'recordType' || key === 'detailRecordType')
    return value === 'REQUESTS' || value === 'DECISIONS'
  if (key === 'period')
    return ['TODAY', 'YESTERDAY', 'PAST_WEEK', 'PAST_MONTH', 'EARLIER', 'UNKNOWN'].includes(
      String(value),
    )
  if (key === 'findingSort') return ['RECENT', 'OCCURRENCES', 'RATIO'].includes(String(value))
  if (key === 'findingStatus') return ['OPEN', 'RESOLVED', 'IGNORED'].includes(String(value))
  if (key === 'history') return typeof value === 'boolean'
  if (key === 'level') return ['info', 'warning', 'error'].includes(String(value))
  if (key === 'component') return ['command', 'ticket_projection'].includes(String(value))
  if (key === 'executionStatus')
    return ['SUCCEEDED', 'PARTIAL_FAILED', 'FAILED', 'NOT_EXECUTED', 'UNKNOWN'].includes(
      String(value),
    )
  if (key === 'stage')
    return [
      'ORIGIN_VALIDATION',
      'CREDENTIAL_AUTHENTICATION',
      'OPERATION_ADMISSION',
      'FIELD_AUTHORIZATION',
    ].includes(String(value))
  if (key === 'status') return Number.isInteger(value) && boundedNumber(value, 100, 599)
  if (key === 'minDurationMs')
    return Number.isInteger(value) && boundedNumber(value, 0, 2_147_483_647)
  if (['evidenceScroll', 'recordScroll'].includes(key)) return boundedNumber(value, 0, 10_000_000)
  if (key === 'recordParents')
    return Array.isArray(value) && value.length <= 8 && value.every((id) => recordValue(id, source))
  if (key === 'recordTrail')
    return (
      Array.isArray(value) &&
      value.length <= 8 &&
      value.every(
        (item) =>
          item &&
          typeof item === 'object' &&
          !Array.isArray(item) &&
          Object.keys(item).every((field) =>
            ['id', 'type', 'scroll', 'focusId', 'tab'].includes(field),
          ) &&
          recordValue(item.id, 'api') &&
          ['REQUESTS', 'DECISIONS'].includes(item.type) &&
          (item.scroll === undefined || boundedNumber(item.scroll, 0, 10_000_000)) &&
          (item.focusId === undefined || recordValue(item.focusId, 'api')) &&
          (item.tab === undefined || ['overview', 'raw', 'related'].includes(item.tab)),
      )
    )
  return boundedText(value)
}

const PLATFORM_SEARCH_KEYS = new Set([
  'view',
  'callId',
  'traceCursor',
  'findingId',
  'findingTool',
  'findingDetector',
  'findingSort',
  'findingStatus',
  'history',
  'findingCursor',
  'findingDay',
  'findingFrom',
  'findingUntil',
  'traceDay',
  'evidenceCursor',
  'evidenceLogin',
  'evidenceCommunity',
  'evidenceRequestId',
  'historyEvidence',
  'reviewEvidence',
  'feedbackCursor',
  'feedbackCategory',
  'baselineRelease',
  'currentRelease',
  'tool',
  'result',
  'failureStage',
  'failureField',
  'missingFailureField',
  'errorCode',
  'requestId',
  'login',
  'communitySlug',
  'client',
  'transport',
  'intent',
  'mcpRelease',
  'apiRelease',
  'windowStart',
  'windowEnd',
  'visibleUntil',
  'windowDays',
  'observation',
])
const validPlatformField = (key: string, value: unknown, view: unknown): boolean => {
  if (!PLATFORM_SEARCH_KEYS.has(key)) return false
  if (key === 'observation')
    return (
      value !== null &&
      typeof value === 'object' &&
      !Array.isArray(value) &&
      Object.entries(value).every(([field, entry]) =>
        validMonitorField(field, entry, view === 'api' ? 'api' : 'logs'),
      )
    )
  if (key === 'view')
    return ['findings', 'overview', 'traces', 'tools', 'feedback', 'logs', 'api'].includes(
      String(value),
    )
  if (['callId', 'findingId'].includes(key)) return uuidValue(value)
  if (key.endsWith('Cursor')) return boundedText(value, 2048)
  if (['history', 'historyEvidence', 'reviewEvidence', 'missingFailureField'].includes(key))
    return typeof value === 'boolean'
  if (['findingDay', 'findingFrom', 'findingUntil', 'traceDay'].includes(key))
    return dayValue(value)
  if (['windowStart', 'windowEnd', 'visibleUntil'].includes(key)) return timeValue(value)
  if (key === 'windowDays') return Number.isInteger(value) && boundedNumber(value, 1, 30)
  if (key === 'findingSort') return ['RECENT', 'OCCURRENCES', 'RATIO'].includes(String(value))
  if (key === 'findingStatus') return ['OPEN', 'RESOLVED', 'IGNORED', 'ALL'].includes(String(value))
  return boundedText(value)
}

const validScopedSearch = (url: URL, community: string, app: TOpen['app']): boolean => {
  if (app !== 'workspace') return false
  const allEntries = Array.from(url.searchParams)
  if (allEntries.some(([key, value]) => key === 'lang' && !['en', 'zh'].includes(value)))
    return false
  const entries = allEntries.filter(([key]) => key !== 'lang')
  if (new Set(allEntries.map(([key]) => key)).size !== allEntries.length) return false
  if (url.pathname === '/mcp-insights') {
    const view = wireValue(url.searchParams.get('view') ?? 'findings')
    return entries.every(([key, value]) => validPlatformField(key, wireValue(value), view))
  }
  const segments = url.pathname.split('/').filter(Boolean)
  if (segments[0] === community && segments[1] === 'monitoring' && segments.length <= 3) {
    const source = segments[2]
    if (!source) return entries.every(([key, value]) => key === 'day' && dayValue(wireValue(value)))
    if (source === 'logs' || source === 'mcp' || source === 'api')
      return entries.every(([key, value]) => validMonitorField(key, wireValue(value), source))
  }
  return false
}

/** 校验受管 UI 的显式本地路径和已登记的类型化查询字段。 */
export const assertUserUIPath = (
  pathname: string,
  community: string,
  app: TOpen['app'],
  root = 'groupher.localhost',
): string => {
  if (
    typeof pathname !== 'string' ||
    pathname.length > 8192 ||
    !pathname.startsWith('/') ||
    pathname.startsWith('//') ||
    /[\\#\u0000-\u001f]/.test(pathname)
  )
    throw new Error('UI navigation requires a bounded local app path.')
  const origin = `https://${app === 'workspace' ? 'ws' : app}.${publicRoot(root)}`
  const target = new URL(pathname, origin)
  const rawPath = pathname.split('?')[0]
  let segments: string[]
  try {
    segments = rawPath
      .split('/')
      .slice(1)
      .map((segment) => decodeURIComponent(segment))
  } catch {
    throw new Error('UI navigation path is invalid.')
  }
  if (segments.at(-1) === '') segments.pop()
  const platform = app === 'workspace' && rawPath === '/mcp-insights'
  if (
    segments.some(
      (segment) =>
        !segment ||
        segment === '.' ||
        segment === '..' ||
        segment.includes('/') ||
        segment.includes('\\'),
    ) ||
    (!platform && ![community, 'home'].includes(segments[0] || ''))
  )
    throw new Error('UI navigation is limited to the owned app routes.')
  if (
    target.origin !== origin ||
    target.pathname !== rawPath ||
    target.hash ||
    (target.search && !validScopedSearch(target, community, app))
  )
    throw new Error('UI navigation query is outside its allowed contract.')
  return target.href
}

/** 链接仅可到当前应用的已校验路由；不扩大用户的真实 Gate 权限。 */
export const assertUserUILinkHref = (
  href: string | null,
  community: string,
  app: TOpen['app'],
  root = 'groupher.localhost',
): string => {
  if (!href || href.length > 8192) throw new Error('UI links require a bounded local href.')
  const origin = `https://${app === 'workspace' ? 'ws' : app}.${publicRoot(root)}`
  const target = new URL(href, origin)
  if (target.origin !== origin || target.hash || target.username || target.password)
    throw new Error('UI links are limited to an allowed local app route.')
  return assertUserUIPath(target.pathname + target.search, community, app, root)
}

/** 每次操作前后重新核对 origin、社区及允许的公开页面状态。 */
export const assertUserUIPageLocation = (
  pageUrl: string,
  community: string,
  app: TOpen['app'],
  root = 'groupher.localhost',
): void => {
  const current = new URL(pageUrl)
  if (
    pageUrl.length > 8192 ||
    current.origin !== `https://${app === 'workspace' ? 'ws' : app}.${publicRoot(root)}` ||
    current.hash
  )
    throw new Error('User browser is outside its allowed application route.')
  assertUserUIPath(current.pathname + current.search, community, app, root)
}

type THistoryPage = {
  url: () => string
  goBack: (options: { waitUntil: 'networkidle'; timeout: number }) => Promise<unknown>
  goForward: (options: { waitUntil: 'networkidle'; timeout: number }) => Promise<unknown>
}

/** 浏览器历史仍受 origin/社区/query 合同限制，拒绝目标后先恢复原合法位置。 */
export async function navigateUserUIHistory(
  page: THistoryPage,
  direction: 'back' | 'forward',
  community: string,
  app: TOpen['app'],
  root = 'groupher.localhost',
) {
  const before = page.url()
  assertUserUIPageLocation(before, community, app, root)
  const move = (next: 'back' | 'forward') =>
    next === 'back'
      ? page.goBack({ waitUntil: 'networkidle', timeout: 45_000 })
      : page.goForward({ waitUntil: 'networkidle', timeout: 45_000 })
  await move(direction)
  try {
    assertUserUIPageLocation(page.url(), community, app, root)
  } catch (error) {
    await move(direction === 'back' ? 'forward' : 'back')
    assertUserUIPageLocation(page.url(), community, app, root)
    if (page.url() !== before) throw new Error('UI history could not restore its allowed position.')
    throw error
  }
  return { url: page.url(), moved: page.url() !== before }
}

export const validateUserUIOperation = (operation: TUserUIOperation): void => {
  if (!operation || typeof operation !== 'object' || !('op' in operation))
    throw new Error('Invalid user UI operation.')
  if (operation.op === 'navigate') {
    if (typeof operation.path !== 'string' || operation.path.length > 8192)
      throw new Error('UI navigation requires a local app path.')
  } else if (operation.op === 'viewport') {
    if (!Object.hasOwn(USER_UI_VIEWPORTS, operation.preset))
      throw new Error('UI viewport must use a registered preset.')
  } else if (operation.op === 'color-scheme') {
    if (operation.scheme !== 'light' && operation.scheme !== 'dark')
      throw new Error('UI color scheme must be light or dark.')
  } else if (operation.op === 'back' || operation.op === 'forward') {
    // 历史操作无额外参数，执行后仍核对已授权路径。
  } else if (operation.op === 'click') {
    if (
      !USER_UI_ROLES.includes(operation.role) ||
      typeof operation.name !== 'string' ||
      operation.name.length === 0 ||
      operation.name.length > 256
    )
      throw new Error('UI click requires an allowed accessible role and name.')
  } else if (operation.op === 'fill') {
    if (
      !['textbox', 'combobox'].includes(operation.role) ||
      typeof operation.name !== 'string' ||
      operation.name.length > 256 ||
      typeof operation.value !== 'string' ||
      operation.value.length > 1000
    )
      throw new Error('UI fill requires a textbox or combobox role, name and bounded value.')
  } else if (operation.op === 'press') {
    if (!USER_UI_KEYS.includes(operation.key)) throw new Error('UI key is not allowed.')
  } else if (operation.op === 'assert-text') {
    if (
      typeof operation.text !== 'string' ||
      operation.text.length === 0 ||
      operation.text.length > 250
    )
      throw new Error('UI text assertion requires bounded visible text.')
  } else if (operation.op !== 'snapshot') {
    throw new Error('Unsupported user UI operation.')
  }
}

export const operateUserBrowser = async (user: TOpen, operation: TUserUIOperation) => {
  if (![user.run, user.alias].every((value) => NAME.test(value)))
    throw new Error('Invalid browser profile identity.')
  validateUserUIOperation(operation)

  const profile = path.join(root, user.run, user.alias)
  const actual = await realpath(profile).catch(() => null)
  if (!actual || actual !== path.join(await realpath(root), user.run, user.alias))
    throw new Error('User browser profile is unavailable.')
  const state = await read(path.join(profile, 'worker.json'))
  if (!Number.isSafeInteger(state?.pid)) throw new Error('User browser is not open.')
  try {
    process.kill(state.pid, 0)
  } catch {
    throw new Error('User browser is not open.')
  }

  return requestBrowser(profile, { id: randomUUID(), action: 'ui', user, operation })
}

const ownedRunRoot = async (run: string, browserRoot: string): Promise<string | null> => {
  if (!NAME.test(run)) throw new Error('Invalid run.')
  const runRoot = path.join(browserRoot, run)
  let actual: string
  try {
    actual = await realpath(runRoot)
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === 'ENOENT') return null
    throw error
  }
  if (actual !== path.join(await realpath(browserRoot), run))
    throw new Error('Refusing to access a symlinked browser run.')
  return runRoot
}

export const closeUserBrowsers = async (run: string, browserRoot = root) => {
  const runRoot = await ownedRunRoot(run, browserRoot)
  if (!runRoot) return
  for (const entry of await readdir(runRoot, { withFileTypes: true })) {
    if (!entry.isDirectory() || !NAME.test(entry.name)) continue
    const profile = path.join(runRoot, entry.name)
    const state = await read(path.join(profile, 'worker.json'))
    if (!state || state.pid === null) continue
    if (!Number.isSafeInteger(state.pid) || state.pid <= 0)
      throw new Error('Invalid browser worker state; refusing to clean this profile.')
    if (!processAlive(state.pid)) continue
    await requestBrowser(profile, { id: randomUUID(), action: 'close' })
    for (let i = 0; i < 40; i++) {
      if (!(await read(path.join(profile, 'worker.json')))?.pid) break
      if (i === 39)
        throw new Error('Browser is still closing; retry clean before deleting its profile.')
      await delay(250)
    }
  }
}

/** Deletes only a validated run's private profiles, after its workers have stopped. */
export const cleanUserBrowsers = async (run: string, browserRoot = root) => {
  const runRoot = await ownedRunRoot(run, browserRoot)
  if (!runRoot) return
  await closeUserBrowsers(run, browserRoot)
  for (const alias of await readdir(runRoot, { withFileTypes: true })) {
    if (
      alias.isDirectory() &&
      NAME.test(alias.name) &&
      (await browserProfileBusy(path.join(runRoot, alias.name)))
    ) {
      throw new Error('A browser still owns this profile; close it before cleanup.')
    }
  }
  await rm(runRoot, { recursive: true })
}

async function worker(profile: string, headless: boolean) {
  const require = createRequire(path.join(REPO_ROOT, 'package.json'))
  const { chromium } = require('@playwright/test') as typeof import('@playwright/test')
  const context = await chromium.launchPersistentContext(path.join(profile, 'chrome'), {
    channel: 'chrome',
    headless,
    viewport: headless ? USER_UI_VIEWPORTS.desktop : null,
  })
  await write(path.join(profile, 'worker.json'), { pid: process.pid })
  context.once('close', () => {
    void write(path.join(profile, 'worker.json'), { pid: null }).finally(() => process.exit())
  })
  process.on('SIGTERM', () => {
    void context.close()
  })
  const page = context.pages()[0] || (await context.newPage())
  let previous = ''
  let busy = false
  const poll = setInterval(async () => {
    if (busy) return
    busy = true
    const request = (await read(path.join(profile, 'request.json'))) as TRequest | null
    try {
      if (!request || request.id === previous) return
      previous = request.id
      if (request.action === 'close') {
        await write(path.join(profile, 'result.json'), { id: request.id, data: { closed: true } })
        clearInterval(poll)
        await context.close()
        return
      }
      const user = request.user!
      if (
        !user ||
        ![user.run, user.alias].every((v) => NAME.test(v)) ||
        path.join(root, user.run, user.alias) !== profile
      )
        throw new Error('Browser identity does not match the owned profile.')
      if (!['workspace', 'community'].includes(user.app))
        throw new Error('Invalid local application.')
      if (request.action === 'ui') {
        if (!request.operation) throw new Error('User UI operation is missing.')
        validateUserUIOperation(request.operation)
        assertUserUIPageLocation(page.url(), user.community, user.app, user.publicRoot)

        if (request.operation.op === 'viewport') {
          const viewport = USER_UI_VIEWPORTS[request.operation.preset]
          await page.setViewportSize({ ...viewport })
          await write(path.join(profile, 'result.json'), {
            id: request.id,
            data: { viewport: request.operation.preset, ...viewport },
          })
          return
        }
        if (request.operation.op === 'color-scheme') {
          await page.emulateMedia({ colorScheme: request.operation.scheme })
          await write(path.join(profile, 'result.json'), {
            id: request.id,
            data: { colorScheme: request.operation.scheme },
          })
          return
        }
        if (request.operation.op === 'back' || request.operation.op === 'forward') {
          const result = await navigateUserUIHistory(
            page,
            request.operation.op,
            user.community,
            user.app,
            user.publicRoot,
          )
          await write(path.join(profile, 'result.json'), {
            id: request.id,
            data: { ...result, title: await page.title() },
          })
          return
        }
        if (request.operation.op === 'navigate') {
          await page.goto(
            assertUserUIPath(request.operation.path, user.community, user.app, user.publicRoot),
            {
              waitUntil: 'networkidle',
              timeout: 45_000,
            },
          )
          assertUserUIPageLocation(page.url(), user.community, user.app, user.publicRoot)
          await write(path.join(profile, 'result.json'), {
            id: request.id,
            data: { url: page.url(), title: await page.title() },
          })
          return
        }

        if (request.operation.op === 'snapshot') {
          const screenshot = userUIScreenshotPath(user.run, user.alias)
          await mkdir(path.dirname(screenshot), { recursive: true })
          await page.screenshot({ path: screenshot })
          const focused = page.locator(':focus').first()
          const focusedControl = (await focused.count())
            ? await focused.evaluate((node) => ({
                role: node.getAttribute('role') || node.tagName.toLowerCase(),
                name: (
                  node.getAttribute('aria-label') ||
                  (['INPUT', 'TEXTAREA', 'SELECT'].includes(node.tagName)
                    ? ''
                    : (node as HTMLElement).innerText || '')
                ).slice(0, 256),
              }))
            : null
          const dialog = page.getByRole('dialog').last()
          const surface = (await dialog.count()) ? dialog : page.locator('body')
          const visibleText = (await surface.innerText()).slice(0, 4_000)
          const controlSnapshots: string[] = []
          for (const role of [
            'button',
            'link',
            'textbox',
            'checkbox',
            'radio',
            'combobox',
            'menuitem',
            'tab',
          ] as const) {
            const controls = await surface.getByRole(role).all()
            for (const control of controls.slice(0, 40)) {
              controlSnapshots.push(await control.ariaSnapshot())
            }
            if (controlSnapshots.length >= 100) break
          }
          await write(path.join(profile, 'result.json'), {
            id: request.id,
            data: {
              url: page.url(),
              title: await page.title(),
              visibleText,
              screenshot,
              focusedControl,
              controls: controlSnapshots.join('\n').slice(0, 4_000),
            },
          })
          return
        }

        if (request.operation.op === 'assert-text') {
          const visibleText = await page.locator('body').innerText()
          const matched = visibleText.includes(request.operation.text)
          if (!matched) throw new Error('Expected visible text was not found.')
          assertUserUIPageLocation(page.url(), user.community, user.app, user.publicRoot)
          await write(path.join(profile, 'result.json'), { id: request.id, data: { matched } })
          return
        }

        if (request.operation.op === 'press') {
          await page.keyboard.press(request.operation.key)
          assertUserUIPageLocation(page.url(), user.community, user.app, user.publicRoot)
          await write(path.join(profile, 'result.json'), {
            id: request.id,
            data: { pressed: true },
          })
          return
        }

        const locator = page.getByRole(request.operation.role, {
          name: request.operation.name,
          exact: true,
        })
        const count = await locator.count()
        if (count !== 1)
          throw new Error(
            `Expected exactly one accessible ${request.operation.role}; found ${count}.`,
          )
        if (request.operation.op === 'click') {
          if (request.operation.role === 'link') {
            const href = assertUserUILinkHref(
              await locator.getAttribute('href'),
              user.community,
              user.app,
              user.publicRoot,
            )
            const target = await locator.getAttribute('target')
            if (target && target !== '_self')
              throw new Error('UI links cannot open another browsing context.')
            if (new URL(href).origin !== new URL(page.url()).origin)
              throw new Error('UI links must stay on the current user app origin.')
          }
          await locator.click()
          assertUserUIPageLocation(page.url(), user.community, user.app, user.publicRoot)
          await write(path.join(profile, 'result.json'), {
            id: request.id,
            data: { clicked: true },
          })
          return
        }
        if (request.operation.op === 'fill') {
          if (
            request.operation.role === 'combobox' &&
            (await locator.evaluate((node) => node.tagName === 'SELECT'))
          ) {
            await locator.selectOption(request.operation.value)
          } else if ((await locator.getAttribute('contenteditable')) === 'true') {
            await locator.click()
            await locator.press(process.platform === 'darwin' ? 'Meta+a' : 'Control+a')
            await locator.press('Backspace')
            await locator.pressSequentially(request.operation.value)
          } else {
            await locator.fill(request.operation.value)
          }
          assertUserUIPageLocation(page.url(), user.community, user.app, user.publicRoot)
          await write(path.join(profile, 'result.json'), { id: request.id, data: { filled: true } })
          return
        }
        throw new Error('Unsupported user UI operation.')
      }
      const domain = publicRoot(user.publicRoot)
      const url = `https://${user.app === 'workspace' ? 'ws' : user.app}.${domain}/${encodeURIComponent(user.community)}/${user.app === 'workspace' ? 'overview' : 'post'}`
      await page.goto(`https://${user.app === 'workspace' ? 'ws' : user.app}.${domain}/health`, {
        waitUntil: 'domcontentloaded',
      })
      const status = await page.evaluate(async (user) => {
        const response = await fetch(
          `https://auth.${user.publicRoot || 'groupher.localhost'}/api/auth/test-login`,
          {
            method: 'POST',
            credentials: 'include',
            headers: { 'Content-Type': 'application/json', 'X-Groupher-CSRF': '1' },
            body: JSON.stringify({
              localUser: {
                run: user.run,
                alias: user.alias,
                community: user.community,
                app: user.app,
              },
            }),
          },
        )
        return response.status
      }, user)
      if (status !== 204)
        throw new Error(
          `Local Auth rejected the account (${status}). Restart Auth/Phoenix through Dev Hub if configuration changed.`,
        )
      await page.goto(url, { waitUntil: 'networkidle', timeout: 45_000 })
      await page.evaluate(verifyLocalTestViewer, user.login)
      const text = await page.locator('body').innerText()
      if (/Sign in required|Sign in to continue|Internal Server Error/.test(text))
        throw new Error('Workspace did not render the authenticated community page.')
      const screenshots = path.join(REPO_ROOT, '.playwright')
      await mkdir(screenshots, { recursive: true })
      const screenshot = path.join(screenshots, `local-test-${user.run}-${user.alias}.png`)
      await page.screenshot({ path: screenshot })
      await write(path.join(profile, 'result.json'), {
        id: request.id,
        data: {
          login: user.login,
          community: user.community,
          url: page.url(),
          title: await page.title(),
          screenshot,
        },
      })
    } catch (error) {
      await write(path.join(profile, 'result.json'), {
        id: request?.id,
        error: error instanceof Error ? error.message : 'Browser operation failed.',
      })
    } finally {
      busy = false
    }
  }, 250)
  process.send?.({ ready: true })
}

if (process.argv[2] === '--worker') {
  worker(process.argv[3], process.argv[4] === 'headless').catch((error) => {
    process.send?.({ error: error instanceof Error ? error.message : 'Browser failed.' })
    process.exitCode = 1
  })
}
