import { execFile } from 'node:child_process'
import { promisify } from 'node:util'

import { databaseTargetForEnvironment } from '../../../local/dev-hub/src/server/database-ownership.ts'
import { resolveCheckout } from '../../../local/dev-hub/src/server/worktree-identity.ts'

type Checkout = {
  root: string
  head: string
  worktreeId: string
  role: 'primary' | 'secondary'
}

type Service = {
  id: string
  status: string
  pid: number
  localUrl: string
  publicUrl: string | null
}

type Snapshot = {
  identity: {
    repoRoot: string
    instanceId: string
    apiOrigin: string
    apiVersion: number
    role: string
    mode: string
  }
  doctor: {
    checkout: Omit<Checkout, 'role'>
    registration: {
      role: string
      slug: string
      run: {
        phase: string
        mode: string
        instanceId: string
        port: number
        servicePorts: Record<string, number>
      }
    }
    databases: {
      dev: {
        target: ReturnType<typeof databaseTargetForEnvironment>
        pending: unknown[]
        unknown: unknown[]
      }
    }
    services: Service[]
    serviceDependencies: { conclusion: { status: string } }
    issues: { component: string }[]
  }
}

const exec = promisify(execFile)

/** 从只读 CLI 快照提取当前 checkout 的受管入口，原始诊断只留在进程内。 */
export function verifyLocalEnvironment(expected: Checkout, snapshot: Snapshot) {
  const { doctor, identity } = snapshot
  const registration = doctor?.registration
  const run = registration?.run
  if (
    !expected.root ||
    !/^[a-f0-9]{40}$/.test(expected.head) ||
    doctor?.checkout?.root !== expected.root ||
    doctor.checkout.head !== expected.head ||
    doctor.checkout.worktreeId !== expected.worktreeId ||
    identity?.repoRoot !== expected.root ||
    identity.role !== expected.role ||
    registration?.role !== expected.role ||
    !run?.instanceId ||
    identity.instanceId !== run.instanceId ||
    identity.apiVersion !== 1 ||
    identity.mode !== 'full' ||
    run.mode !== 'full' ||
    run.phase !== 'running' ||
    !Number.isInteger(run.port) ||
    run.port < 1 ||
    run.port > 65535 ||
    identity.apiOrigin !== `http://127.0.0.1:${run.port}`
  ) {
    throw new Error('System 环境身份不符')
  }

  const target = databaseTargetForEnvironment({ ...expected, slug: registration.slug }, 'dev')
  const dev = doctor.databases?.dev
  if (
    !dev?.target ||
    dev.target.database !== target.database ||
    dev.target.hostname !== target.hostname ||
    dev.target.port !== target.port ||
    dev.target.worktreeId !== target.worktreeId ||
    dev.target.purpose !== 'dev' ||
    !Array.isArray(dev.pending) ||
    dev.pending.length ||
    !Array.isArray(dev.unknown) ||
    dev.unknown.length ||
    !Array.isArray(doctor.issues) ||
    doctor.issues.some((issue) => issue.component !== 'database:test')
  ) {
    throw new Error('System 开发库或环境诊断未通过')
  }

  if (
    doctor.serviceDependencies?.conclusion?.status !== 'running' ||
    !Array.isArray(doctor.services)
  )
    throw new Error('System 服务未就绪')
  const services = ['phoenix', 'auth', 'community'].map((id) => {
    const matches = doctor.services.filter((item) => item.id === id)
    const service = matches[0]
    if (
      matches.length !== 1 ||
      service.status !== 'running' ||
      !Number.isInteger(service.pid) ||
      service.pid <= 0 ||
      !service.localUrl
    ) {
      throw new Error('System 服务未就绪')
    }
    const local = new URL(service.localUrl)
    if (
      local.protocol !== 'http:' ||
      local.hostname !== '127.0.0.1' ||
      local.username ||
      local.password ||
      !local.port ||
      (expected.role === 'secondary' && Number(local.port) !== run.servicePorts?.[id])
    ) {
      throw new Error('System 服务绑定不符')
    }
    return { id, pid: service.pid, origin: local.origin, publicUrl: service.publicUrl }
  })
  const community = services.find((service) => service.id === 'community')!
  const publicUrl = new URL(community.publicUrl ?? '')
  const domain = expected.role === 'secondary' ? `groupher-${registration.slug}` : 'groupher'
  if (
    publicUrl.origin !== `https://community.${domain}.localhost` ||
    publicUrl.username ||
    publicUrl.password
  ) {
    throw new Error('System Community 入口不符')
  }
  return {
    root: expected.root,
    head: expected.head,
    worktreeId: expected.worktreeId,
    instanceId: run.instanceId,
    database: target.database,
    origin: publicUrl.origin,
    services: services.map(({ id, pid, origin }) => ({ id, pid, origin })),
  }
}

async function readSnapshot(root: string): Promise<Snapshot> {
  const read = async (...args: string[]) => {
    const env = { ...process.env }
    delete env.GROUPHER_USER_TOKEN
    const { stdout } = await exec('pnpm', ['--silent', 'devhub', ...args], {
      cwd: root,
      env,
      timeout: 30_000,
      maxBuffer: 4 * 1024 * 1024,
    })
    return JSON.parse(stdout)
  }
  const doctor = await read('doctor', '--service', 'community', '--json')
  const identity = await read('identity')
  return { doctor, identity }
}

/** 绑定候选版本和服务实例，写入及回收前重新核对同一环境。 */
export async function openLocalEnvironment(
  root: string,
  head: string,
  read: typeof readSnapshot = readSnapshot,
) {
  if (process.env.CI === 'true') throw new Error('本地 System 环境拒绝 CI 入口')
  const checkout = await resolveCheckout(root).catch(() => {
    throw new Error('System checkout 不可用')
  })
  const expected: Checkout = {
    root: checkout.root,
    worktreeId: checkout.worktreeId,
    role: checkout.isMainWorktree ? 'primary' : 'secondary',
    head,
  }
  const inspect = async () => {
    try {
      return verifyLocalEnvironment(expected, await read(expected.root))
    } catch {
      throw new Error('System 环境核验失败')
    }
  }
  const initial = await inspect()
  return Object.freeze({
    ...initial,
    async assertCurrent() {
      if (JSON.stringify(await inspect()) !== JSON.stringify(initial))
        throw new Error('System 环境已变化')
    },
  })
}

export type LocalEnvironment = Awaited<ReturnType<typeof openLocalEnvironment>>
