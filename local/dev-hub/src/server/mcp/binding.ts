import { readFile, realpath } from 'node:fs/promises'
import path from 'node:path'

import { verifyCheckoutClaim } from '../checkout-claim.ts'
import type { TEnvironment, TRegistry, TRun } from '../environment-registry.ts'
import { isHubProcessAlive, processStartTime } from '../hub-process.ts'
import { registryRoot } from '../storage-paths.ts'
import { resolveCheckout, type TCheckoutIdentity } from '../worktree-identity.ts'

/** 仅在两次身份核验均通过后交付完整服务快照。 */
export type HubRead =
  | { state: 'live'; services: unknown }
  | { state: 'offline' | 'unauthorized' | 'instance_conflict' | 'protocol_mismatch' }

type Failure = Exclude<HubRead['state'], 'live'>
type Registration = { environment: TEnvironment; run?: TRun }
const conflict = 'instance_conflict'

async function readJson(file: string) {
  try {
    return JSON.parse(await readFile(file, 'utf8'))
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === 'ENOENT') return null
    throw error
  }
}

// 登记写入采用原子替换。现有登记入口会创建目录和锁，查询只读取已发布的快照。
async function registration(
  directory: string,
  checkout: TCheckoutIdentity,
): Promise<Registration | Failure> {
  const primary = await readJson(path.join(directory, 'primary.json'))
  const registry: TRegistry | null = await readJson(path.join(directory, 'registry.json'))
  if (!registry && !primary) return 'unauthorized'
  if (
    primary?.version !== 1 ||
    registry?.version !== 1 ||
    !Array.isArray(registry.environments) ||
    !registry.runs ||
    typeof registry.runs !== 'object' ||
    Array.isArray(registry.runs)
  )
    return conflict

  const environments = registry.environments
  for (const key of ['root', 'slug', 'worktreeId'] as const) {
    if (new Set(environments.map((item) => item[key])).size !== environments.length) return conflict
  }
  const owners = environments.filter((item) => item.role === 'primary')
  const owner = owners[0]
  if (
    owners.length !== 1 ||
    owner.root !== primary.root ||
    owner.commonDir !== primary.commonDir ||
    owner.claimToken !== primary.claimToken
  )
    return conflict

  const environment = environments.find((item) => item.root === checkout.root)
  if (!environment)
    return environments.some((item) => item.worktreeId === checkout.worktreeId)
      ? conflict
      : 'unauthorized'
  if (
    environment.worktreeId !== checkout.worktreeId ||
    environment.commonDir !== checkout.commonDir ||
    !['primary', 'secondary'].includes(environment.role) ||
    !/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(environment.slug)
  )
    return conflict

  const claim = path.join(checkout.root, 'local/dev-hub/config/checkout-claim.json')
  if ((await realpath(claim)) !== claim) return conflict
  await verifyCheckoutClaim(checkout.root, checkout.worktreeId, environment.claimToken)

  const run = registry.runs[checkout.worktreeId]
  if (run === undefined) return { environment }
  if (
    !run ||
    !Number.isInteger(run.port) ||
    run.port < 1 ||
    run.port > 65535 ||
    typeof run.instanceId !== 'string' ||
    !/^[a-f0-9-]{36}$/.test(run.instanceId) ||
    !Number.isInteger(run.starterPid) ||
    run.starterPid < 1 ||
    !Number.isFinite(Date.parse(run.deadline)) ||
    run.retiredPorts?.includes(run.port) ||
    Object.values(run.servicePorts ?? {}).includes(run.port) ||
    !['full', 'control-only'].includes(run.mode) ||
    !['starting', 'running'].includes(run.phase) ||
    (run.phase === 'running' &&
      (!Number.isInteger(run.pid) ||
        !run.pid ||
        run.pid < 1 ||
        !Number.isFinite(Date.parse(run.processStartedAt ?? ''))))
  )
    return conflict
  for (const [id, other] of Object.entries(registry.runs)) {
    if (
      id !== checkout.worktreeId &&
      (other.port === run.port ||
        other.instanceId === run.instanceId ||
        other.retiredPorts?.includes(run.port) ||
        Object.values(other.servicePorts ?? {}).includes(run.port))
    )
      return conflict
  }
  return { environment, run }
}

async function get(origin: string, endpoint: 'identity' | 'services') {
  let response: Response
  try {
    response = await fetch(origin + '/api/' + endpoint, {
      method: 'GET',
      redirect: 'manual',
      signal: AbortSignal.timeout(2000),
    })
  } catch {
    return { error: 'offline' as const }
  }
  if (response.status === 401 || response.status === 403) return { error: 'unauthorized' as const }
  if (response.status === 409) return { error: conflict } as const
  if (response.status >= 500) return { error: 'offline' as const }
  if (response.status !== 200) return { error: 'protocol_mismatch' as const }
  try {
    return { value: await response.json() }
  } catch {
    return { error: 'protocol_mismatch' as const }
  }
}

/** 固定宿主 checkout 与启动时登记的实例，禁止自动接管新实例。 */
export async function bindHub(root: string) {
  return bindRegisteredHub(root, registryRoot())
}

/** 通过指定的登记目录绑定实例，供隔离夹具复用生产读取逻辑。 */
export async function bindRegisteredHub(root: string, directory: string) {
  const checkout = await resolveCheckout(root)
  if ((await realpath(root)) !== checkout.root) throw new Error('宿主路径必须指向 checkout 根目录')
  const initial = await registration(directory, checkout).catch((): Failure => conflict)
  const workspaceId = checkout.worktreeId
  const workspace = 'workspace-' + workspaceId.slice(0, 8)
  let blocked: Failure | undefined = typeof initial === 'string' ? initial : undefined

  async function verify(): Promise<{ origin: string } | Failure> {
    if (typeof initial === 'string') return initial
    try {
      const current = await resolveCheckout(root)
      if (
        current.root !== checkout.root ||
        current.commonDir !== checkout.commonDir ||
        current.worktreeId !== workspaceId ||
        (await realpath(root)) !== checkout.root
      )
        return conflict
      const state = await registration(directory, current)
      if (typeof state === 'string') return state === 'unauthorized' ? conflict : state
      const { environment, run } = state
      if (
        environment.claimToken !== initial.environment.claimToken ||
        environment.role !== initial.environment.role ||
        environment.slug !== initial.environment.slug
      )
        return conflict
      if (!run) return 'offline'
      const pinned = initial.run
      if (
        !pinned ||
        run.instanceId !== pinned.instanceId ||
        run.port !== pinned.port ||
        run.mode !== pinned.mode ||
        run.pid !== pinned.pid ||
        run.processStartedAt !== pinned.processStartedAt
      )
        return conflict
      if (run.phase !== 'running' || !isHubProcessAlive(run.pid!)) return 'offline'
      if ((await processStartTime(run.pid!)) !== run.processStartedAt) return conflict
      const origin = 'http://127.0.0.1:' + run.port
      const identity = await get(origin, 'identity')
      if (identity.error) return identity.error
      const remote = identity.value
      if (
        remote?.apiVersion !== 1 ||
        typeof remote.repoRoot !== 'string' ||
        typeof remote.instanceId !== 'string' ||
        typeof remote.apiOrigin !== 'string' ||
        typeof remote.mode !== 'string' ||
        typeof remote.role !== 'string'
      )
        return 'protocol_mismatch'
      if (
        remote.repoRoot !== checkout.root ||
        remote.apiOrigin !== origin ||
        remote.instanceId !== run.instanceId ||
        remote.mode !== run.mode ||
        remote.role !== environment.role
      )
        return conflict
      return { origin }
    } catch {
      return conflict
    }
  }

  function fail(state: Failure): HubRead {
    if (state !== 'offline') blocked ??= state
    return { state: blocked ?? state }
  }

  async function read(): Promise<HubRead> {
    if (blocked) return { state: blocked }
    const before = await verify()
    if (typeof before === 'string') return fail(before)
    const snapshot = await get(before.origin, 'services')
    const after = await verify()
    if (typeof after === 'string' && after !== 'offline') return fail(after)
    if (snapshot.error) return fail(snapshot.error)
    if (!Array.isArray(snapshot.value?.services)) return fail('protocol_mismatch')
    if (typeof after === 'string') return fail(after)
    if (blocked) return { state: blocked }
    return { state: 'live', services: snapshot.value }
  }

  return { workspaceId, workspace, read }
}
