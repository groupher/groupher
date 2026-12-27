import assert from 'node:assert/strict'
import { mkdir, mkdtemp, readFile, rm, symlink, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import test from 'node:test'
import { runScenarioSupervisor } from './hub-supervisor.mjs'
import { recoverScenario } from './recover.mjs'
import { digest, workingRevision } from './select.mjs'
import { root } from './validate.mjs'
import { assertNoResidualRuns, recoverRun } from '../../scenarios/support/environment/recovery.ts'

test('Hub 仍存活时，可回收已退出监督进程的失败、超时和未清理运行', async (t) => {
  const base = join(root, '.playwright/scenarios')
  await mkdir(base, { recursive: true })
  const fixture = await mkdtemp(join(base, 'hub-supervisor-'))
  t.after(() => rm(fixture, { recursive: true, force: true }))
  const cases = join(fixture, '.playwright/scenarios')
  await mkdir(cases, { recursive: true })
  await mkdir(join(fixture, 'scripts/scenarios'), { recursive: true })
  await symlink(
    join(root, 'scripts/scenarios/system.bun.ts'),
    join(fixture, 'scripts/scenarios/system.bun.ts'),
  )
  const worker = join(fixture, 'worker.mjs')
  await writeFile(
    worker,
    `
    import { serveScenarioSupervisor } from ${JSON.stringify(new URL('./hub-supervisor.mjs', import.meta.url).href)}
    import { superviseSystem } from ${JSON.stringify(new URL('../../scenarios/support/environment/supervise.ts', import.meta.url).href)}
    serveScenarioSupervisor(async ({ environment, plan, unit, sample, mode }, signal, progress) => {
      const result = await superviseSystem(
        { ...environment, assertCurrent: async () => {} }, plan, unit, sample,
        async run => ({ run, status: mode === 'partial' ? 'partial' : 'cleaned' }),
        mode === 'timeout' ? 250 : 3000,
        { signal, cleanup: async run => ({ run, status: 'cleaned' }) },
      )
      progress(1)
      return { passed: result.status === 0, cleanup: result.cleanup }
    })
  `,
  )
  const key = 'post.fixture'
  const environment = {
    root: fixture,
    origin: 'https://community.groupher-fixture.localhost',
    head: 'b'.repeat(40),
    worktreeId: '1234567890abcdef',
    database: 'fixture_dev',
    instanceId: 'fixture',
    assertCurrent: async () => {},
  }
  const revision = workingRevision()
  for (const [mode, assertion] of [
    ['failure', 'throw new Error("fixture failure")'],
    ['timeout', 'await Bun.sleep(10_000)'],
    ['partial', 'return undefined'],
  ]) {
    const source = join(cases, mode + '.ts')
    await writeFile(
      source,
      `export async function run(step) { await step('observe', async () => { ${assertion} }) }`,
    )
    const unit = { key, source, steps: ['observe'] }
    const payload = {
      version: 1,
      candidate: environment.head,
      revision,
      selected: {
        system: { [key]: { key, environment: 'local', seedUsers: [] } },
      },
    }
    const plan = { ...payload, id: digest(payload) }
    const request = {
      environment: { ...environment, assertCurrent: undefined },
      plan: plan.id,
      unit,
      sample: join(cases, mode + '.json'),
      mode,
    }
    const seen = []
    const result = await runScenarioSupervisor(request, new AbortController().signal, {
      worker,
      progress: (count) => seen.push(count),
    })
    assert.deepEqual(seen, [1])
    assert.deepEqual(result, { passed: false, cleanup: 'pending' }, mode)
    const record = JSON.parse(
      await readFile(join(fixture, '.tmp/scenario-recovery/active.json'), 'utf8'),
    )
    assert.notEqual(record.supervisor, process.pid)
    assert.throws(() => process.kill(record.supervisor, 0), { code: 'ESRCH' })
    await assert.rejects(assertNoResidualRuns(environment), /未核实/)
    const recover = (target) => (_, selected, task, run) =>
      recoverRun(target, { plan: selected.id, key: task.key, run }, async (current) => ({
        run: current,
        status: 'cleaned',
      }))
    await assert.rejects(
      recoverScenario(plan, key, record.run, recover({ ...environment, instanceId: 'wrong' })),
      /归属/,
    )
    await recoverScenario(plan, key, record.run, recover(environment))
    await assertNoResidualRuns(environment)
    const nextSource = join(cases, mode + '-next.ts')
    await writeFile(
      nextSource,
      "export async function run(step) { await step('observe', () => {}) }",
    )
    const next = await runScenarioSupervisor(
      {
        ...request,
        mode: 'ok',
        unit: { ...unit, source: nextSource },
        sample: join(cases, mode + '-next.json'),
      },
      new AbortController().signal,
      { worker },
    )
    assert.deepEqual(next, { passed: true, cleanup: 'cleaned' }, mode)
  }
  const source = join(cases, 'cancel.ts')
  const sample = join(cases, 'cancel.json')
  const controller = new AbortController()
  await writeFile(
    source,
    "export async function run(step) { await step('observe', () => Bun.sleep(10_000)) }",
  )
  const pending = runScenarioSupervisor(
    {
      environment: { ...environment, assertCurrent: undefined },
      plan: 'a'.repeat(64),
      unit: { key, source, steps: ['observe'] },
      sample,
      mode: 'cancel',
    },
    controller.signal,
    { worker },
  )
  for (let i = 0; i < 100; i++) {
    if ((await readFile(sample, 'utf8').catch(() => '')).includes('interrupted')) break
    await Bun.sleep(20)
  }
  controller.abort()
  assert.deepEqual(await pending, { passed: false, cleanup: 'cleaned' })
  await assertNoResidualRuns(environment)
})
