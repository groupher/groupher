import { createServer } from 'node:net'

import type { TEnvironment, TRun } from './environment-registry.ts'
import { isHubProcessAlive, processStartTime } from './hub-process.ts'
import { SERVICE_DEFINITIONS } from './services.ts'
import type { TCheckoutIdentity } from './worktree-identity.ts'

export type THubHealth = {
  status: 'starting' | 'running' | 'stopped' | 'orphaned' | 'unresponsive' | 'conflict'
  message: string
  origin: string
  listeners: Array<{ service: string; port: number }>
}

/** 主环境没有隔离端口表，仍需核对它的产品服务端口。 */
export function hubServicePorts(environment: TEnvironment, run: TRun): Record<string, number> {
  if (run.mode !== 'full') return {}
  if (run.servicePorts) return run.servicePorts
  if (environment.role === 'secondary') return {}
  return Object.fromEntries(
    SERVICE_DEFINITIONS.filter((service) => service.command && service.port).map((service) => [
      service.id,
      service.port!,
    ]),
  )
}

async function listening(port: number): Promise<boolean> {
  return new Promise((resolve, reject) => {
    const probe = createServer()
    probe.once('error', (error: NodeJS.ErrnoException) => {
      if (error.code === 'EADDRINUSE' || error.code === 'EACCES') resolve(true)
      else reject(error)
    })
    probe.listen({ host: '127.0.0.1', port, exclusive: true }, () =>
      probe.close(() => resolve(false)),
    )
  })
}

/** 只读核对存活、进程身份及 API 身份；不会修改登记或结束进程。 */
export async function inspectHubRun(
  identity: TCheckoutIdentity,
  environment: TEnvironment,
  run: TRun,
): Promise<THubHealth> {
  const origin = `http://127.0.0.1:${run.port}`
  const result = (
    status: THubHealth['status'],
    message: string,
    listeners: THubHealth['listeners'] = [],
  ): THubHealth => ({ status, message, origin, listeners })
  if (run.phase === 'starting' && Date.parse(run.deadline) > Date.now())
    return result('starting', 'Hub 正在启动，请等待启动完成。')
  let alive: boolean
  try {
    alive = isHubProcessAlive(run.phase === 'running' ? run.pid! : run.starterPid)
    if (
      alive &&
      run.phase === 'running' &&
      (await processStartTime(run.pid!)) !== run.processStartedAt
    )
      return result('conflict', '登记的 PID 已被其他进程复用；保留登记，不操作该进程。')
  } catch {
    return result('conflict', '无法核验登记的进程身份；保留登记供检查。')
  }
  if (!alive) {
    const ports = {
      hub: run.port,
      ...hubServicePorts(environment, run),
      ...Object.fromEntries((run.retiredPorts || []).map((port) => [`retired-${port}`, port])),
    }
    const listeners = (
      await Promise.all(
        Object.entries(ports).map(async ([service, port]) =>
          (await listening(port)) ? { service, port } : null,
        ),
      )
    ).filter((item): item is { service: string; port: number } => item !== null)
    return listeners.length
      ? result(
          'orphaned',
          `Hub 进程已退出，但仍有端口监听：${listeners.map((item) => `${item.service}:${item.port}`).join(', ')}。保留登记，不自动结束残留服务。`,
          listeners,
        )
      : result('stopped', 'Hub 进程已退出且相关端口已释放；运行 pnpm devhub up 可恢复。')
  }
  if (run.phase === 'starting')
    return result('unresponsive', '启动已超时，但启动进程仍在运行；保留登记。')
  try {
    const response = await fetch(`${origin}/api/identity`, {
      signal: AbortSignal.timeout(1000),
      redirect: 'error',
    })
    if (!response.ok)
      return result('unresponsive', `Hub 身份接口返回 ${response.status}；保留登记。`)
    const remote = await response.json()
    if (
      remote.repoRoot !== identity.root ||
      remote.apiOrigin !== origin ||
      remote.instanceId !== run.instanceId ||
      remote.apiVersion !== 1 ||
      remote.mode !== run.mode ||
      remote.role !== environment.role
    )
      return result('conflict', 'Hub API 身份与登记不一致；保留登记，不接管其他实例。')
    return result('running', 'Hub 进程与 API 身份核验通过。')
  } catch {
    return result('unresponsive', '登记进程仍在，但 Hub 身份接口无响应；保留登记。')
  }
}

export class HubUnavailableError extends Error {
  constructor(readonly health: THubHealth) {
    super(health.message)
  }
}
