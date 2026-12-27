import { fork } from 'node:child_process'
import { fileURLToPath } from 'node:url'

/** 等待本轮监督进程退出后才把结算结果返回给 Hub。 */
export function runScenarioSupervisor(
  payload,
  signal,
  { worker = fileURLToPath(new URL('./hub-worker.mjs', import.meta.url)), progress } = {},
) {
  if (signal.aborted) return Promise.resolve({ passed: false, cleanup: 'cleaned' })
  return new Promise((resolve) => {
    const child = fork(worker, [], {
      execPath: process.execPath,
      execArgv: [],
      stdio: ['ignore', 'ignore', 'ignore', 'ipc'],
    })
    let result
    let failed = false
    child.on('message', (message) => {
      if (message?.type === 'progress' && Number.isSafeInteger(message.completed))
        progress?.(message.completed)
      if (
        message?.type === 'result' &&
        typeof message.passed === 'boolean' &&
        ['cleaned', 'pending', 'unconfirmed'].includes(message.cleanup)
      )
        result = { passed: message.passed, cleanup: message.cleanup }
    })
    child.once('error', () => {
      failed = true
    })
    child.once('close', (code) => {
      signal.removeEventListener('abort', cancel)
      resolve(!failed && code === 0 && result ? result : { passed: false, cleanup: 'unconfirmed' })
    })
    const send = (message) => {
      if (!child.connected) return
      child.send(message, (error) => {
        if (error && child.connected) child.disconnect()
      })
    }
    const cancel = () => send({ type: 'cancel' })
    signal.addEventListener('abort', cancel, { once: true })
    send({ type: 'run', payload })
    if (signal.aborted) cancel()
  })
}

/** 子进程只承接一次执行，IPC 断开时请求取消并完成进程内回收。 */
export function serveScenarioSupervisor(execute) {
  const controller = new AbortController()
  let started = false
  process.on('disconnect', () => controller.abort())
  process.on('message', async (message) => {
    if (message?.type === 'cancel') {
      controller.abort()
      return
    }
    if (started || message?.type !== 'run') return
    started = true
    let result
    try {
      result = await execute(message.payload, controller.signal, (completed) => {
        if (process.connected) process.send({ type: 'progress', completed }, () => {})
      })
    } catch {
      result = { passed: false, cleanup: 'unconfirmed' }
    }
    if (process.connected) {
      process.send({ type: 'result', ...result }, () => {
        if (process.connected) process.disconnect()
      })
    }
  })
}
