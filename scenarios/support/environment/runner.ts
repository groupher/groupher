import { isSystemRun } from '../../../scripts/scenarios/seed-run.ts'
import { openActor } from '../actors/actor.ts'
import { createLocalSeed } from '../seed/local.ts'
import { openLocalEnvironment, type LocalEnvironment } from './local.ts'
import { assertNoResidualRuns, recoverRun } from './recovery.ts'
import { superviseSystem } from './supervise.ts'
import { openGithubEnvironment } from './github.ts'

type Unit = {
  key: string
  source: string
  steps: string[]
  environment: 'local' | 'github'
  seedUsers: string[]
}
type Plan = { id: string; candidate: string }
type Step = (name: string, assert: () => unknown) => Promise<void>
type Actor = Awaited<ReturnType<typeof openActor>>
type Phase = 'environment' | 'seed-prepare' | 'seed-user' | 'session' | 'actor' | 'case'
export type LocalContext = {
  community: string
  actor: (alias: string) => Promise<Actor>
  publishPost: (
    key: string,
    title: string,
    markdown: string,
  ) => Promise<{ articleId: string; snapshotId: string }>
}

function cleanup(environment: LocalEnvironment, unit: Unit, interrupted = false) {
  return (run: string) =>
    createLocalSeed(environment, run).cleanup(
      ['owner', 'editor', 'limited', ...unit.seedUsers],
      interrupted,
    )
}

/** 父进程只在受管环境通过核验且无未结记录时分配新的 Seed run。 */
export async function executeLocal(
  root: string,
  plan: Plan,
  unit: Unit,
  file: string,
  control?: { signal: AbortSignal; instance: string },
) {
  let environment: LocalEnvironment
  try {
    environment = await (
      unit.environment === 'github' ? openGithubEnvironment : openLocalEnvironment
    )(root, plan.candidate)
    if (control && (unit.environment !== 'local' || environment.instanceId !== control.instance))
      throw new Error('System 受管实例不匹配')
    await assertNoResidualRuns(environment)
  } catch {
    return {
      status: 1,
      blocked: true,
      stage: 'environment',
      reason: 'System 环境未就绪或存在未结记录',
    }
  }
  if (control?.signal.aborted) return { status: 1, blocked: true, reason: 'System 已取消' }
  const result = await superviseSystem(
    environment,
    plan.id,
    unit,
    file,
    cleanup(environment, unit),
    180_000,
    control && { signal: control.signal, cleanup: cleanup(environment, unit, true) },
  )
  return { ...result, instanceId: environment.instanceId }
}

/** 外层按原计划中的执行键和明确的 run 回收，禁止从目录名推断业务归属。 */
export async function recoverLocalCase(root: string, plan: Plan, unit: Unit, run: string) {
  const environment = await (
    unit.environment === 'github' ? openGithubEnvironment : openLocalEnvironment
  )(root, plan.candidate)
  await recoverRun(
    environment,
    { plan: plan.id, key: unit.key, run },
    cleanup(environment, unit, true),
  )
}

/** 子进程先复核监督方绑定的实例，再准备本轮专属身份和社区。 */
export async function runLocalCase(
  unit: Unit,
  step: Step,
  run: (step: Step, context: LocalContext) => Promise<void>,
  hooks = { openLocalEnvironment, createLocalSeed, openActor },
  stage: (phase: Phase) => void = () => {},
) {
  stage('environment')
  const seedRun = process.env.SCENARIO_SEED_RUN
  const head = process.env.SCENARIO_HEAD
  if (!isSystemRun(seedRun) || !head) throw new Error('System 未取得受管执行身份')
  const environment = await (
    unit.environment === 'github' ? openGithubEnvironment : hooks.openLocalEnvironment
  )(process.cwd(), head)
  if (environment.instanceId !== process.env.SCENARIO_INSTANCE_ID)
    throw new Error('System 受管实例已变化')
  const seed = hooks.createLocalSeed(environment, seedRun)
  const actors = new Map<string, Promise<Actor>>()
  const actor = (alias: string) => {
    if (!actors.has(alias)) {
      const open = async () => {
        stage('session')
        const session = alias === 'guest' ? null : await seed.login(alias)
        stage('actor')
        const result = await hooks.openActor(environment, session)
        stage('case')
        return result
      }
      actors.set(alias, open())
    }
    return actors.get(alias)!
  }
  try {
    stage('seed-prepare')
    const { community } = await seed.prepareCommunity()
    stage('seed-user')
    for (const alias of unit.seedUsers) await seed.createUser(alias)
    stage('session')
    const owner = await seed.login('owner')
    stage('case')
    await run(step, {
      community,
      actor,
      publishPost: (key, title, markdown) => seed.publishPost(owner, key, title, markdown),
    })
  } finally {
    seed.close()
    for (const result of await Promise.allSettled(actors.values())) {
      if (result.status === 'fulfilled') result.value.close()
    }
  }
}
