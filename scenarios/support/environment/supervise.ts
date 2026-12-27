import { spawn } from 'node:child_process'
import { isAbsolute, relative } from 'node:path'

import type { LocalEnvironment } from './local.ts'
import { newRun, reserveRecovery } from './recovery.ts'

type Unit = { key: string; source: string; steps: string[] }
type Cleanup = (run: string) => Promise<{ run: string; status: string }>

/** 仅监督本轮 Bun 子进程。外层负责批次准入和失败后的显式回收。 */
export async function superviseSystem(
  environment: LocalEnvironment,
  plan: string,
  unit: Unit,
  sample: string,
  cleanup: Cleanup,
  timeoutMs: number,
  cancellation?: { signal: AbortSignal; cleanup: Cleanup },
) {
  if (process.platform === 'win32' || !Number.isSafeInteger(timeoutMs) || timeoutMs <= 0)
    throw new Error('System 监督环境或时限无效')
  const output = relative(environment.root, sample)
  if (!isAbsolute(sample) || !output.startsWith('.playwright/scenarios/'))
    throw new Error('System 样本位置无效')
  const run = newRun()
  const recovery = await reserveRecovery(environment, { plan, key: unit.key, run })
  const env: NodeJS.ProcessEnv = {
    ...process.env,
    SCENARIO_UNIT: JSON.stringify(unit),
    SCENARIO_SAMPLE: sample,
    SCENARIO_SEED_RUN: run,
    SCENARIO_INSTANCE_ID: environment.instanceId,
    SCENARIO_HEAD: environment.head,
  }
  delete env.GROUPHER_USER_TOKEN
  let child
  try {
    child = spawn(
      process.execPath,
      ['test', '--timeout', String(timeoutMs), './scripts/scenarios/system.bun.ts'],
      {
        cwd: environment.root,
        env,
        detached: true,
        stdio: ['pipe', 'ignore', 'ignore'],
      },
    )
  } catch {
    await recovery.launchFailed()
    throw new Error('System 子进程启动失败')
  }
  const exited = new Promise<number>((resolve) => {
    child.once('error', () => resolve(1))
    child.once('exit', (code) => resolve(code ?? 1))
  })
  const pid = child.pid
  if (!pid) {
    await recovery.launchFailed()
    throw new Error('System 子进程启动失败')
  }
  child.stdin.on('error', () => {})
  let timedOut = false
  const terminate = () => {
    if (child.exitCode !== null || child.signalCode !== null) return
    try {
      process.kill(-pid, 'SIGKILL')
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== 'ESRCH')
        throw new Error('System 进程组终止失败')
    }
  }
  let timer: ReturnType<typeof setTimeout> | undefined
  const deadline = new Promise<number>((_, reject) => {
    timer = setTimeout(() => {
      timedOut = true
      try {
        terminate()
      } catch {
        reject(new Error('System 进程组终止失败'))
        return
      }
      timer = setTimeout(() => reject(new Error('System 子进程未退出')), 5000)
    }, timeoutMs)
  })
  let cancelDeadline: ReturnType<typeof setTimeout> | undefined
  let cancel = () => {}
  const cancelled = new Promise<never>((_, reject) => {
    const stop = () => {
      try {
        terminate()
        cancelDeadline = setTimeout(() => reject(new Error('System 取消未退出')), 5000)
      } catch (error) {
        reject(error)
      }
    }
    cancel = stop
  })
  let status: number
  try {
    await recovery.started(pid)
    cancellation?.signal.addEventListener('abort', cancel, { once: true })
    if (cancellation?.signal.aborted) cancel()
    else child.stdin.end('start')
    status = await Promise.race([exited, deadline, cancelled])
  } catch {
    child.stdin.destroy()
    terminate()
    return {
      run,
      status: 1,
      stage: 'supervisor',
      reason: 'System 监督记录失败',
      cleanup: 'pending',
    }
  } finally {
    cancellation?.signal.removeEventListener('abort', cancel)
    clearTimeout(cancelDeadline)
    clearTimeout(timer)
  }
  try {
    await recovery.exited()
  } catch {
    return {
      run,
      status: 1,
      stage: 'supervisor',
      reason: 'System 进程组未确认退出',
      cleanup: 'pending',
    }
  }
  if (cancellation?.signal.aborted) {
    try {
      await recovery.cleanup(cancellation.cleanup)
      return { run, status: 1, reason: 'System 已取消', cleanup: 'cleaned' }
    } catch {
      return {
        run,
        status: 1,
        stage: 'cleanup',
        reason: 'System 取消后清理未确认',
        cleanup: 'pending',
      }
    }
  }
  if (timedOut || status !== 0) {
    return {
      run,
      status: status || 1,
      reason: timedOut ? '监督超时' : '原生执行失败',
      cleanup: 'pending',
    }
  }
  try {
    await recovery.cleanup(cleanup)
  } catch {
    return { run, status: 1, stage: 'cleanup', reason: 'System 清理未确认', cleanup: 'pending' }
  }
  return { run, status: 0, cleanup: 'cleaned' }
}
