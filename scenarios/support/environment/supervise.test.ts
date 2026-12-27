import { expect, test } from 'bun:test'
import { spawn } from 'node:child_process'
import { mkdir, mkdtemp, readFile, readdir, rm, symlink, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

import { assertNoResidualRuns, newRun, recoverRun, reserveRecovery } from './recovery.ts'
import { superviseSystem } from './supervise.ts'

const plan = 'a'.repeat(64)
const key = 'post.upvote.fixture'

test('新 run 保留 96 位随机量且可直接作为社区 slug', () => {
  const first = newRun()
  expect(first).toMatch(/^sys-[a-f0-9]{24}$/)
  expect(first.length).toBe(28)
  expect(newRun()).not.toBe(first)
})

test('准备与登录异常只记录固定阶段，清理异常保留回收记录', async () => {
  for (const phase of ['seed-prepare', 'session', 'cleanup']) {
    const { environment, directory, remove } = await fixture()
    try {
      const module = new URL('./runner.ts', import.meta.url).href
      const source = join(directory, 'fixture.ts')
      await writeFile(
        source,
        `
        export async function run(step) {
          const { runLocalCase } = await import(${JSON.stringify(module)})
          const fail = () => { throw new Error('secret-token') }
          const hooks = {
            openLocalEnvironment: async () => ({ instanceId: 'fixture' }),
            createLocalSeed: (_, run) => ({
              prepareCommunity: async () => '${phase}' === 'seed-prepare' ? fail() : { community: run },
              login: async () => '${phase}' === 'session' ? fail() : {},
              close() {},
            }),
          }
          let stage
          try {
            await runLocalCase({ seedUsers: [] }, step, async () => step('ok', () => {}), hooks,
              (value) => { stage = value })
          } catch {
            await Bun.write(${JSON.stringify(join(directory, 'phase'))}, stage)
            throw new Error('secret-token')
          }
        }
      `,
      )
      const sample = join(directory, 'sample.json')
      const result = await superviseSystem(
        environment,
        plan,
        { key, source, steps: ['ok'] },
        sample,
        async () => {
          throw new Error('secret-token')
        },
        3000,
      )
      expect(result.status).toBe(1)
      expect(result.cleanup).toBe('pending')
      expect(JSON.stringify(result)).not.toContain('secret-token')
      expect(await readFile(sample, 'utf8')).not.toContain('secret-token')
      if (phase === 'cleanup') expect(result.stage).toBe('cleanup')
      else expect(await readFile(join(directory, 'phase'), 'utf8')).toBe(phase)
      await expect(assertNoResidualRuns(environment)).rejects.toThrow('未核实')
    } finally {
      await remove()
    }
  }
})

async function fixture() {
  const base = fileURLToPath(new URL('../../../.playwright/scenarios/', import.meta.url))
  await mkdir(base, { recursive: true })
  const root = await mkdtemp(join(base, 'supervisor-'))
  const directory = join(root, '.playwright/scenarios')
  await mkdir(directory, { recursive: true })
  await mkdir(join(root, 'scripts/scenarios'), { recursive: true })
  await symlink(
    fileURLToPath(new URL('../../../scripts/scenarios/system.bun.ts', import.meta.url)),
    join(root, 'scripts/scenarios/system.bun.ts'),
  )
  const environment = {
    root,
    origin: 'https://community.groupher-fixture.localhost',
    head: 'b'.repeat(40),
    worktreeId: '1234567890abcdef',
    database: 'fixture_dev',
    instanceId: 'fixture',
    services: [],
    assertCurrent: async () => {},
  }
  return { environment, directory, remove: () => rm(root, { recursive: true, force: true }) }
}

test('监督先登记归属，原生退出且清理确认后才释放本轮记录', async () => {
  const { environment, directory, remove } = await fixture()
  try {
    const source = join(directory, 'fixture.ts')
    const sample = join(directory, 'sample.json')
    await writeFile(
      source,
      `
      export async function run(step) {
        await step('ok', () => {
          if (!process.env.SCENARIO_SEED_RUN || process.env.GROUPHER_USER_TOKEN)
            throw new Error('Invalid fixture identity')
        })
      }
    `,
    )
    const result = await superviseSystem(
      environment,
      plan,
      { key, source, steps: ['ok'] },
      sample,
      async (run) => {
        const file = join(environment.root, '.tmp/scenario-recovery', run + '.json')
        const record = JSON.parse(await readFile(file, 'utf8'))
        expect(record).toMatchObject({ run, key, plan, state: 'cleaning' })
        return { run, status: 'cleaned' }
      },
      3000,
    )
    expect(result.status).toBe(0)
    expect(JSON.parse(await readFile(sample, 'utf8')).status).toBe('passed')
    await assertNoResidualRuns(environment)
  } finally {
    await remove()
  }
})

test('子进程强杀保留已完成步骤和回收记录，旧记录阻止新批次', async () => {
  const { environment, directory, remove } = await fixture()
  try {
    const source = join(directory, 'fixture.ts')
    const sample = join(directory, 'sample.json')
    await writeFile(
      source,
      `
      export async function run(step) {
        await step('ok', () => {})
        await step('wait', () => process.kill(process.pid, 'SIGKILL'))
      }
    `,
    )
    const result = await superviseSystem(
      environment,
      plan,
      { key, source, steps: ['ok', 'wait'] },
      sample,
      async () => {
        throw new Error('不得自动清理失败现场')
      },
      3000,
    )
    expect(result.status).toBe(1)
    expect(JSON.parse(await readFile(sample, 'utf8'))).toMatchObject({
      status: 'failed',
      steps: [{ step: 'ok', status: 'passed' }],
      failure: { type: 'interrupted', step: 'wait' },
    })
    expect((await readdir(join(environment.root, '.tmp/scenario-recovery'))).sort()).toEqual([
      'active.json',
      result.run + '.json',
    ])
    await expect(assertNoResidualRuns(environment)).rejects.toThrow('未核实')
    expect(newRun()).not.toBe(result.run)
  } finally {
    await remove()
  }
})

test('拒绝重复占用、错误环境和未退出监督进程，清理未确认时保留记录', async () => {
  const { environment, remove } = await fixture()
  try {
    const scope = { key, plan, run: newRun() }
    const reservation = await reserveRecovery(environment, scope)
    await expect(reserveRecovery(environment, scope)).rejects.toThrow()
    const child = spawn(process.execPath, ['-e', ''], { detached: true, stdio: 'ignore' })
    const exited = new Promise<void>((resolve) => child.once('exit', () => resolve()))
    await reservation.started(child.pid!)
    await exited
    await reservation.exited()
    const clean = async (run: string) => ({ run, status: 'cleaned' })
    await expect(recoverRun({ ...environment, instanceId: 'other' }, scope, clean)).rejects.toThrow(
      '归属',
    )
    await expect(recoverRun(environment, { ...scope, key: 'other' }, clean)).rejects.toThrow('归属')
    await expect(recoverRun(environment, scope, clean)).rejects.toThrow('监督进程仍存在')
    await expect(reservation.cleanup(async (run) => ({ run, status: 'partial' }))).rejects.toThrow(
      '未完成',
    )
    await expect(assertNoResidualRuns(environment)).rejects.toThrow('未核实')
  } finally {
    await remove()
  }
})

test('同一环境并发准入只有一个获胜，启动失败释放槽位', async () => {
  const { environment, remove } = await fixture()
  try {
    const results = await Promise.allSettled(
      [newRun(), newRun()].map((run) => reserveRecovery(environment, { key, plan, run })),
    )
    const winner = results.filter((result) => result.status === 'fulfilled')
    expect(winner).toHaveLength(1)
    await winner[0].value.launchFailed()
    await assertNoResidualRuns(environment)
    const next = await reserveRecovery(environment, { key, plan, run: newRun() })
    await next.launchFailed()
  } finally {
    await remove()
  }
})

test('仍有存活进程组时保留记录并禁止清理，确认退出后才可结束', async () => {
  const { environment, remove } = await fixture()
  try {
    const lease = await reserveRecovery(environment, { key, plan, run: newRun() })
    const child = spawn(process.execPath, ['-e', 'setTimeout(() => {}, 5000)'], {
      detached: true,
      stdio: 'ignore',
    })
    const stopped = new Promise((resolve) => child.once('exit', resolve))
    try {
      await lease.started(child.pid!)
      await expect(lease.exited()).rejects.toThrow('进程组仍存在')
      await expect(lease.cleanup(async (run) => ({ run, status: 'cleaned' }))).rejects.toThrow()
    } finally {
      child.kill('SIGKILL')
      await stopped
    }
    await lease.exited()
    await lease.cleanup(async (run) => ({ run, status: 'cleaned' }))
    await assertNoResidualRuns(environment)
  } finally {
    await remove()
  }
})

test('监督进程强杀后仅按原计划和本轮身份恢复，迟到回收不能触及新 run', async () => {
  const { environment, remove } = await fixture()
  try {
    const scope = { plan, key, run: newRun() }
    const module = new URL('./recovery.ts', import.meta.url).href
    const source = `
      import { spawn } from 'node:child_process'
      import { reserveRecovery } from ${JSON.stringify(module)}
      const environment = { ...${JSON.stringify(environment)}, assertCurrent: async () => {} }
      const lease = await reserveRecovery(environment, ${JSON.stringify(scope)})
      const child = spawn(process.execPath, ['-e', ''], { detached: true, stdio: 'ignore' })
      const stopped = new Promise(resolve => child.once('exit', resolve))
      await lease.started(child.pid)
      await stopped
      process.kill(process.pid, 'SIGKILL')
    `
    const child = spawn(process.execPath, ['-e', source], {
      cwd: environment.root,
      stdio: 'ignore',
    })
    const signal = await new Promise((resolve) => child.once('exit', (_, value) => resolve(value)))
    expect(signal).toBe('SIGKILL')
    await expect(assertNoResidualRuns(environment)).rejects.toThrow('未核实')
    const cleaned: string[] = []
    const clean = async (run: string) => {
      cleaned.push(run)
      return { run, status: 'cleaned' }
    }
    await expect(
      recoverRun(environment, { ...scope, plan: 'b'.repeat(64) }, clean),
    ).rejects.toThrow('归属')
    await recoverRun(environment, scope, clean)
    await assertNoResidualRuns(environment)
    const next = { ...scope, run: newRun() }
    await reserveRecovery(environment, next)
    await expect(recoverRun(environment, scope, clean)).rejects.toThrow()
    expect(cleaned).toEqual([scope.run])
    expect((await readdir(join(environment.root, '.tmp/scenario-recovery'))).sort()).toEqual([
      'active.json',
      next.run + '.json',
    ])
  } finally {
    await remove()
  }
})

test('受监督的 Bun 子进程使用独立身份，父进程回收后生成分片', async () => {
  const { environment, directory, remove } = await fixture()
  try {
    const module = new URL('./runner.ts', import.meta.url).href
    const source = join(directory, 'fixture.ts')
    await writeFile(
      source,
      `
    export async function run(step) {
    const { runLocalCase } = await import(${JSON.stringify(module)})
    const aliases = new Set()
    const closed = new Set()
    const hooks = {
      openLocalEnvironment: async () => ({ instanceId: 'fixture' }),
      createLocalSeed: (_, run) => ({
        prepareCommunity: async () => ({ community: run }),
        createUser: async (alias) => aliases.add(alias),
        login: async (alias) => ({ alias }),
        close: () => closed.add('seed'),
      }),
      openActor: async (_, session) => {
        const alias = session?.alias ?? 'guest'
        return { alias, close: () => closed.add(alias) }
      },
    }
    await runLocalCase({ seedUsers: ['member'] }, step, async (step, context) => {
      await step('identity', async () => {
        const [owner, member, guest] = await Promise.all(['owner','member','guest'].map(context.actor))
        if (context.community !== process.env.SCENARIO_SEED_RUN || !aliases.has('member') ||
            owner.alias !== 'owner' || member.alias !== 'member' || guest.alias !== 'guest' ||
            (await context.actor('member')) !== member) throw new Error('Invalid actor isolation')
      })
    }, hooks)
    if (closed.size !== 4) throw new Error('Unclosed fixture')
    }
  `,
    )
    const unit = { key, source, steps: ['identity'] }
    const calls = []
    const result = await superviseSystem(
      environment,
      plan,
      unit,
      join(directory, 'sample.json'),
      async (run) => {
        calls.push(run)
        return { status: 'cleaned', run }
      },
      10000,
    )
    expect(result.status).toBe(0)
    expect(calls).toEqual([result.run])
    expect(JSON.parse(await readFile(join(directory, 'sample.json'), 'utf8')).status).toBe('passed')
  } finally {
    await remove()
  }
})

test('取消真实子进程后核对所有权，未能清理时保留回收记录', async () => {
  const { environment, directory, remove } = await fixture()
  try {
    const source = join(directory, 'cancel.ts')
    const sample = join(directory, 'sample.json')
    const controller = new AbortController()
    const cleaned = []
    await writeFile(
      source,
      `
      export async function run(step) {
        await step('ok', () => {})
        await step('wait', () => Bun.sleep(10_000))
      }
    `,
    )
    const result = superviseSystem(
      environment,
      plan,
      { key, source, steps: ['ok', 'wait'] },
      sample,
      async () => {
        throw new Error('未进入正常结束')
      },
      5000,
      {
        signal: controller.signal,
        cleanup: async (run) => {
          cleaned.push(run)
          return { run, status: 'partial' }
        },
      },
    )
    for (let i = 0; i < 100; i++) {
      const raw = await readFile(sample, 'utf8').catch(() => '')
      if (raw.includes('"step":"wait"')) break
      await Bun.sleep(20)
    }
    controller.abort()
    const receipt = await result
    expect(receipt).toMatchObject({ status: 1, stage: 'cleanup', cleanup: 'pending' })
    expect(cleaned).toEqual([receipt.run])
    expect(JSON.parse(await readFile(sample, 'utf8'))).toMatchObject({
      status: 'failed',
      steps: [{ step: 'ok', status: 'passed' }],
    })
    await expect(assertNoResidualRuns(environment)).rejects.toThrow('未核实')
  } finally {
    await remove()
  }
})
