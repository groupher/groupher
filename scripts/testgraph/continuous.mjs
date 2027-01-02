import { localVerification } from './environment.mjs'
import { execFileSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import {
  existsSync,
  mkdirSync,
  readFileSync,
  writeFileSync,
  renameSync,
  rmSync,
  lstatSync,
  realpathSync,
} from 'node:fs'
import { resolve, join, relative } from 'node:path'
import { pathToFileURL } from 'node:url'
import { testPath } from './archive.mjs'
import { digest } from '../verification/plan.mjs'
import { inspectWorkspace } from '../verification/workspace.mjs'

const git = (root, args) =>
  execFileSync('git', args, { cwd: root, encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 })
const split = (value) => value.split('\0').filter(Boolean)

/** 连续模式只接受本树命名会话，读状态不启动验证。 */
export function continuousPath(root, session) {
  if (!/^[a-zA-Z0-9][a-zA-Z0-9_-]{0,79}$/.test(session ?? '')) {
    throw new Error('invalid-continuous-session')
  }
  return join(root, '.playwright/testgraph/continuous', session + '.json')
}

/** 只读加载本树连续会话，核对版本、会话及工作树身份。 */
export function readContinuous(root, session) {
  const file = continuousPath(root, session)
  if (!existsSync(file)) return null
  const state = JSON.parse(readFileSync(file, 'utf8'))
  if (state.schema !== 1 || state.session !== session || state.root !== resolve(root)) {
    throw new Error('continuous-identity-mismatch')
  }
  if (!Array.isArray(state.steps) || !Array.isArray(state.pendingFailures)) {
    throw new Error('invalid-continuous-state')
  }
  return state
}

/** 绑定整份补丁、未跟踪输入及父版本，拒绝运行期间变化和跨树复用。 */
export function continuousInput(root, base) {
  const version = inspectWorkspace(root, base)
  const files = [
    ...new Set([
      ...split(git(root, ['diff', '--no-renames', '--name-only', '-z', base, '--'])),
      ...split(git(root, ['ls-files', '--others', '--exclude-standard', '-z'])),
    ]),
  ].sort()
  const after = inspectWorkspace(root, base)
  if (digest(version) !== digest(after)) throw new Error('continuous-input-drift')
  return {
    head: version.candidateCommit,
    files,
    digest: digest(version),
  }
}

const safeTest = (file) =>
  typeof file === 'string' &&
  testPath(file) &&
  !file.split('/').includes('..') &&
  !file.includes('\\')

/** 最终收据只允许本树 UUID 运行目录，读取前拒绝逃逸和软链接。 */
export function finalReceiptDigest(root, receipt, execution) {
  if (typeof receipt !== 'string') throw new Error('continuous-final-receipt-missing')
  const path = resolve(receipt)
  const local = relative(resolve(root), path).replaceAll('\\', '/')
  if (
    !/^\.playwright\/testgraph\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/result\.json$/.test(
      local,
    )
  ) {
    throw new Error('continuous-final-receipt-path')
  }
  if (!lstatSync(path).isFile() || realpathSync(path) !== join(realpathSync(root), local)) {
    throw new Error('continuous-final-receipt-path')
  }
  const contents = readFileSync(path)
  const result = JSON.parse(contents)
  if (
    result.id !== local.split('/')[2] ||
    result.id !== execution?.id ||
    result.publication === 'unavailable' ||
    typeof result.bind?.verificationId !== 'string' ||
    !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/.test(result.bind.verificationId) ||
    !Number.isSafeInteger(result.bind.attempt) ||
    result.bind.attempt < 1 ||
    !execution.bind ||
    digest(result.bind) !== digest(execution.bind) ||
    result.exit !== 0 ||
    result.full !== true ||
    !(result.reconciled > 0) ||
    !Array.isArray(result.issues) ||
    result.issues.length
  )
    throw new Error('continuous-final-receipt-incomplete')
  return digest(contents.toString('utf8'))
}

/** 查询只读取当前输入及受限终态收据，历史完成状态不自动等同当前签收。 */
export function continuousStatus(root, session, input = continuousInput) {
  const state = readContinuous(root, session)
  if (!state) return null
  let freshness = 'unknown'
  let receiptCurrent = false
  try {
    const current = input(root, state.base)
    const bound = state.final?.input ?? state.steps.at(-1)?.input
    freshness = current.digest === bound?.digest ? 'current' : 'stale'
    if (state.final)
      receiptCurrent =
        finalReceiptDigest(root, state.final.receipt, state.final) === state.final.receiptDigest
  } catch {
    /* 输入或收据缺失不能签收。 */
  }
  return {
    ...state,
    freshness,
    receiptCurrent,
    acceptedCurrent: state.status === 'complete' && freshness === 'current' && receiptCurrent,
  }
}

/** 历史失败先回放，直接改测和同路径测试只作为反馈，不证明影响范围。 */
export function feedbackFiles(root, changed, pendingFailures) {
  const selected = []
  const add = (file) => {
    if (safeTest(file) && existsSync(join(root, 'backend/api', file)) && !selected.includes(file)) {
      selected.push(file)
    }
  }
  for (const file of pendingFailures) {
    if (!safeTest(file)) throw new Error('invalid-continuous-failure-path')
    add(file)
  }
  for (const path of changed) {
    if (path.startsWith('backend/api/test/') || path.startsWith('backend/api/dev/seed/')) {
      add(path.slice('backend/api/'.length))
    }
    if (path.startsWith('backend/api/lib/') && path.endsWith('.ex')) {
      add('test/' + path.slice('backend/api/lib/'.length, -3) + '_test.exs')
    }
  }
  return selected
}

function lockOwner() {
  let startedAt = null
  try {
    const start = execFileSync('ps', ['-o', 'lstart=', '-p', String(process.pid)], {
      encoding: 'utf8',
      env: { ...process.env, TZ: 'UTC', LC_ALL: 'C' },
    })
    startedAt = new Date(start.trim() + ' UTC').toISOString()
  } catch {
    // 无法核验启动身份时禁止按 PID 回收遗留锁。
  }
  return JSON.stringify({ pid: process.pid, startedAt, token: randomUUID() })
}

/** 本地反馈周期；只有最终完整验证、输入稳定且无执行缺口才能结束会话。 */
export async function runContinuous({
  root = resolve('.'),
  session,
  base,
  args,
  requiresFull = false,
  automatic = false,
  forceFull = false,
  finalize = false,
  input = continuousInput,
  runFeedback,
  runFull,
  resolveHints,
  now = () => Date.now(),
}) {
  root = resolve(root)
  if (!localVerification()) throw new Error('continuous-local-only')
  const file = continuousPath(root, session)
  mkdirSync(join(root, '.playwright/testgraph/continuous'), { recursive: true })
  const lock = file + '.lock'
  const owner = lockOwner()
  writeFileSync(lock, owner, { flag: 'wx' })
  let state
  const save = () => {
    const temp = file + '.' + randomUUID()
    try {
      writeFileSync(temp, JSON.stringify(state, null, 2), { flag: 'wx' })
      renameSync(temp, file)
    } finally {
      rmSync(temp, { force: true })
    }
  }
  try {
    state = readContinuous(root, session)
    if (state?.status === 'complete' && automatic) {
      // 保留上一轮完整记录。持锁到新状态写入，避免不同进程同时续接。
      writeFileSync(file + '.' + randomUUID() + '.completed', JSON.stringify(state), { flag: 'wx' })
      state = null
    }
    state ??= {
      schema: 1,
      session,
      root,
      base,
      args,
      status: 'pending',
      createdAt: now(),
      steps: [],
      pendingFailures: [],
      requiresFull: false,
    }
    if (state.status === 'complete') throw new Error('continuous-session-complete')
    if (state.base !== base || digest(state.args) !== digest(args)) {
      throw new Error('continuous-contract-changed')
    }
    const startedAt = now()
    const before = input(root, state.base)
    const priorFailures = [...state.pendingFailures]
    let resolver = { scope: 'resolver-module', reason: 'full-request', files: [], hits: 0 }
    if (!finalize && !forceFull) {
      try {
        const hints = resolveHints ?? (await import('./daily.mjs')).historicalResolverFeedback
        resolver = await hints({ root, args, changed: before.files })
      } catch (error) {
        resolver = {
          scope: 'resolver-module',
          reason: 'unavailable: ' + error.message,
          files: [],
          hits: 0,
        }
      }
    }
    const files = [
      ...new Set([
        ...feedbackFiles(root, before.files, priorFailures),
        ...feedbackFiles(root, [], resolver.files),
      ]),
    ]
    const step = {
      attempt: state.steps.length + 1,
      startedAt,
      input: before,
      finalize,
      files,
      feedbackOnly: !finalize,
      status: 'running',
      requiresFull,
      resolver,
    }
    if (state.status === 'running') step.recoveredInterruptedAttempt = state.steps.at(-1)?.attempt
    state.steps.push(step)
    state.status = 'running'
    state.requiresFull = true
    state.final = null
    save()
    console.log(
      '[TestGraph continuous]',
      JSON.stringify({
        session,
        attempt: step.attempt,
        finalize,
        state: file,
        feedbackOnly: !finalize,
      }),
    )
    try {
      // 未找到可信反馈文件时扩大到完整原生范围，不能把空候选当成通过。
      const full = finalize || forceFull || !files.length
      step.execution = full ? 'full' : 'feedback'
      const onProgress = (partial) => {
        if (!Array.isArray(partial.failures) || partial.failures.some((file) => !safeTest(file))) {
          throw new Error('invalid-continuous-failure-path')
        }
        step.partialFailures = [...new Set(partial.failures)]
        state.pendingFailures = [...new Set([...state.pendingFailures, ...partial.failures])]
        step.receipt = partial.receipt ?? null
        save()
      }
      const result = full
        ? await runFull({ args, changed: before.files, base: state.base, onProgress })
        : await runFeedback({
            args,
            files,
            priorityFiles: state.pendingFailures.filter((file) => files.includes(file)),
            attempt: step.attempt,
            session,
            onProgress,
          })
      if (!Number.isInteger(result.exit) || !Array.isArray(result.failures)) {
        throw new Error('invalid-continuous-result')
      }
      if (result.failures.some((path) => !safeTest(path)))
        throw new Error('invalid-continuous-failure-path')
      step.exit = result.exit
      step.failures = result.failures
      step.receipt = result.receipt ?? null
      const after = input(root, state.base)
      // 首尾相同也不能证明全量执行器观察到的中间输入相同。
      if (full) step.monitoredDigest = result.inputDigest ?? null
      step.stable =
        before.digest === after.digest &&
        (!full || !result.complete || result.inputDigest === before.digest)
      if (!step.stable) step.exit ||= 1
      const executed = full ? null : new Set(files)
      state.pendingFailures = [
        ...new Set([
          ...state.pendingFailures.filter(
            (path) =>
              !(
                step.stable &&
                result.exit === 0 &&
                (!full || result.complete === true) &&
                (full || executed.has(path))
              ),
          ),
          ...result.failures,
        ]),
      ]
      const complete = finalize && step.stable && result.exit === 0 && result.complete === true
      if (finalize && !complete) step.exit ||= 1
      if (!step.stable || (finalize && !complete)) {
        step.error = !step.stable ? 'continuous-input-drift' : 'continuous-final-incomplete'
        console.error('[TestGraph continuous]', step.error)
      }
      step.status = !step.stable ? 'drifted' : step.exit === 0 ? 'passed' : 'failed'
      state.status = complete ? 'complete' : 'pending'
      if (complete) {
        const receiptDigest = finalReceiptDigest(root, step.receipt, result)
        state.pendingFailures = []
        state.final = {
          id: result.id,
          bind: result.bind,
          attempt: step.attempt,
          input: before,
          receipt: step.receipt,
          receiptDigest,
          complete: true,
          completedAt: now(),
        }
      }
    } catch (error) {
      step.status = 'interrupted'
      step.exit = 1
      step.error = error.message
      console.error('[TestGraph continuous]', error.message)
      state.status = 'pending'
      state.pendingFailures = [
        ...new Set([...priorFailures, ...state.pendingFailures, ...(step.failures ?? [])]),
      ]
    }
    step.finishedAt = now()
    step.wallMs = step.finishedAt - step.startedAt
    save()
    console.log(
      '[TestGraph continuous]',
      JSON.stringify({
        session,
        attempt: step.attempt,
        status: state.status,
        exit: step.exit,
        feedbackOnly: !finalize,
        pendingFailures: state.pendingFailures,
        requiresFull: state.requiresFull,
        state: file,
      }),
    )
    return { exit: step.exit, state }
  } finally {
    if (existsSync(lock) && readFileSync(lock, 'utf8') === owner) rmSync(lock)
  }
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  const state = continuousStatus(resolve('.'), process.argv[2] ?? 'default')
  if (!state) {
    console.error('continuous-session-not-found')
    process.exitCode = 1
  } else {
    console.log(JSON.stringify(state, null, 2))
  }
}
