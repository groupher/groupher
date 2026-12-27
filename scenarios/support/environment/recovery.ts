import { randomBytes } from 'node:crypto'
import { link, lstat, mkdir, open, readFile, readdir, rename, unlink } from 'node:fs/promises'
import { join } from 'node:path'

import { isSystemRun } from '../../../scripts/scenarios/seed-run.ts'
import type { LocalEnvironment } from './local.ts'

type Environment = Pick<
  LocalEnvironment,
  'root' | 'head' | 'instanceId' | 'worktreeId' | 'database' | 'origin' | 'assertCurrent'
>
type Scope = { plan: string; key: string; run: string }
type State = 'launching' | 'running' | 'exited' | 'cleaning'
type Record = Scope & {
  version: 1
  worktreeId: string
  head: string
  instanceId: string
  database: string
  origin: string
  supervisor: number
  group: number | null
  state: State
}

/** 每次尝试分配新身份，重跑同一执行键也不会复用旧社区。 */
export function newRun() {
  return 'sys-' + randomBytes(12).toString('hex')
}

async function directory(root: string) {
  let path = root
  for (const name of ['.tmp', 'scenario-recovery']) {
    path = join(path, name)
    await mkdir(path, { mode: 0o700 }).catch((error: NodeJS.ErrnoException) => {
      if (error.code !== 'EEXIST') throw error
    })
    const stat = await lstat(path)
    if (!stat.isDirectory() || stat.uid !== process.getuid?.() || (stat.mode & 0o022) !== 0)
      throw new Error('System 回收目录归属不符')
    if (name === 'scenario-recovery' && (stat.mode & 0o077) !== 0)
      throw new Error('System 回收目录权限过宽')
  }
  return path
}

async function save(file: string, record: Record) {
  const temp = file + '.tmp'
  const handle = await open(temp, 'wx', 0o600)
  try {
    await handle.writeFile(JSON.stringify(record))
    await handle.sync()
  } finally {
    await handle.close()
  }
  await rename(temp, file)
}

/** 只探测进程组是否还存在，无法确认时保留现场。 */
export function groupStopped(group: number) {
  if (!Number.isSafeInteger(group) || group <= 1) return false
  try {
    process.kill(-group, 0)
    return false
  } catch (error) {
    return (error as NodeJS.ErrnoException).code === 'ESRCH'
  }
}

/** 在启动前落盘，所有状态变更均由本轮监督进程串行执行。 */
export async function reserveRecovery(environment: Environment, scope: Scope) {
  if (
    !isSystemRun(scope.run) ||
    !/^[a-f0-9]{64}$/.test(scope.plan) ||
    !/^[a-z][a-z0-9.-]*$/.test(scope.key)
  )
    throw new Error('System 回收范围无效')
  await environment.assertCurrent()
  const root = await directory(environment.root)
  const file = join(root, scope.run + '.json')
  const initial: Record = {
    version: 1,
    plan: scope.plan,
    key: scope.key,
    run: scope.run,
    worktreeId: environment.worktreeId,
    head: environment.head,
    instanceId: environment.instanceId,
    database: environment.database,
    origin: environment.origin,
    supervisor: process.pid,
    group: null,
    state: 'launching',
  }
  const handle = await open(file, 'wx', 0o600)
  try {
    await handle.writeFile(JSON.stringify(initial))
    await handle.sync()
  } finally {
    await handle.close()
  }
  // 同一 checkout 只有一个准入槽。先写完整归属，硬链接竞争成功后才允许启动。
  const active = join(root, 'active.json')
  try {
    await link(file, active)
  } catch {
    await unlink(file)
    throw new Error('System 已有运行或待回收记录')
  }
  let current = initial
  const transition = async (from: State, state: State, group = current.group) => {
    if (current.state !== from || (await readFile(file, 'utf8')) !== JSON.stringify(current))
      throw new Error('System 回收记录已变化')
    const next = { ...current, state, group }
    await save(file, next)
    current = next
  }
  return {
    async launchFailed() {
      if (
        current.state !== 'launching' ||
        (await readFile(file, 'utf8')) !== JSON.stringify(current)
      )
        throw new Error('System 启动状态已改变')
      await unlink(active)
      await unlink(file)
    },
    async started(group: number) {
      if (!Number.isSafeInteger(group) || group <= 1) throw new Error('System 进程组无效')
      await transition('launching', 'running', group)
    },
    async exited() {
      if (!current.group || !groupStopped(current.group)) throw new Error('System 进程组仍存在')
      await transition('running', 'exited')
    },
    async cleanup(clean: (run: string) => Promise<{ run: string; status: string }>) {
      await environment.assertCurrent()
      await transition('exited', 'cleaning')
      const result = await clean(scope.run)
      if (result.run !== scope.run || result.status !== 'cleaned')
        throw new Error('System 清理未完成')
      await environment.assertCurrent()
      if ((await readFile(file, 'utf8')) !== JSON.stringify(current))
        throw new Error('System 回收记录已变化')
      await unlink(active)
      await unlink(file)
    },
  }
}

/** 新一轮启动前检查旧记录，拒绝猜测归属或按前缀回收资源。 */
export async function assertNoResidualRuns(environment: Environment) {
  await environment.assertCurrent()
  const root = await directory(environment.root)
  if ((await readdir(root)).includes('active.json')) throw new Error('System 存在未核实的回收记录')
}

function supervisorStopped(pid: number) {
  if (!Number.isSafeInteger(pid) || pid <= 1) throw new Error('System 监督进程身份未确认')
  try {
    process.kill(pid, 0)
    throw new Error('System 监督进程仍存在')
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== 'ESRCH') throw error
  }
}

/** 外层任务只按已知身份恢复。旧监督进程、进程组或记录无法核实时拒绝清理。 */
export async function recoverRun(
  environment: Environment,
  scope: Scope,
  clean: (run: string) => Promise<{ run: string; status: string }>,
) {
  if (!isSystemRun(scope.run)) throw new Error('System 回收范围无效')
  await environment.assertCurrent()
  const root = await directory(environment.root)
  const file = join(root, scope.run + '.json')
  const active = join(root, 'active.json')
  const admission: Record = JSON.parse(await readFile(active, 'utf8'))
  if (admission.run !== scope.run || admission.plan !== scope.plan || admission.key !== scope.key)
    throw new Error('System 旧运行归属不符')
  const candidates = (await readdir(root)).filter(
    (name) => name === scope.run + '.json' || name.startsWith(scope.run + '.claim-'),
  )
  if (candidates.length !== 1) throw new Error('System 回收记录不唯一')
  const current = join(root, candidates[0])
  if (current !== file) supervisorStopped(Number(candidates[0].split('.claim-')[1]))
  const stat = await lstat(current)
  if (!stat.isFile() || stat.uid !== process.getuid?.() || (stat.mode & 0o077) !== 0)
    throw new Error('System 回收记录归属不符')
  const raw = await readFile(current, 'utf8')
  const record: Record = JSON.parse(raw)
  if (
    record.version !== 1 ||
    record.plan !== scope.plan ||
    record.key !== scope.key ||
    record.run !== scope.run ||
    record.head !== environment.head ||
    record.worktreeId !== environment.worktreeId ||
    record.database !== environment.database ||
    record.origin !== environment.origin ||
    record.instanceId !== environment.instanceId ||
    admission.supervisor !== record.supervisor ||
    !['launching', 'running', 'exited', 'cleaning'].includes(record.state) ||
    (record.state === 'launching'
      ? record.group !== null
      : !record.group || !groupStopped(record.group))
  ) {
    throw new Error('System 旧运行归属或终止状态未确认')
  }
  supervisorStopped(record.supervisor)
  // 原子转移本轮记录，回收方中断后下一次可按准确的旧 PID 重新认领。
  const claim = file.slice(0, -5) + '.claim-' + process.pid
  await rename(current, claim)
  try {
    // 只有写入 running 且发出启动信号后，子进程才可能取得 Seed 资源。
    const result =
      record.state === 'launching' ? { run: scope.run, status: 'cleaned' } : await clean(scope.run)
    await environment.assertCurrent()
    if (
      result.run !== scope.run ||
      result.status !== 'cleaned' ||
      (await readFile(claim, 'utf8')) !== raw
    )
      throw new Error('System 回收未完成')
    await unlink(active)
  } catch (error) {
    await rename(claim, file)
    throw error
  }
  await unlink(claim)
}
