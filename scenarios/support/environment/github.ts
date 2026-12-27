import { execFile } from 'node:child_process'
import { realpath } from 'node:fs/promises'
import { promisify } from 'node:util'

import {
  ciSeedDatabase,
  ciSeedServices,
  scenarioPorts,
} from '../../../local/dev-hub/src/server/seed/ci.ts'
import { resolveCheckout } from '../../../local/dev-hub/src/server/worktree-identity.ts'
import type { LocalEnvironment } from './local.ts'

const exec = promisify(execFile)

/** 仅接受全栈工作流独占的 GitHub 托管 job，沿用已有 Seed 数据库准入。 */
export function githubTarget() {
  const database = ciSeedDatabase()
  const origin = `http://community.groupher.localhost:${scenarioPorts.community}`
  if (
    process.env.RUNNER_ENVIRONMENT !== 'github-hosted' ||
    process.env.GITHUB_JOB !== 'scenarios' ||
    process.env.MIX_ENV !== 'dev' ||
    process.env.E2E_COMMUNITY_URL !== origin ||
    !/^\d+$/.test(process.env.GITHUB_RUN_ATTEMPT ?? '') ||
    !process.env.GITHUB_WORKSPACE
  )
    throw new Error('System GitHub 运行身份不符')
  return {
    database,
    origin,
    instanceId: `github-${process.env.GITHUB_RUN_ID}-${process.env.GITHUB_RUN_ATTEMPT}`,
  }
}

/** 每轮写入前复核 checkout、运行身份和受管服务，Seed 服务端独立核对实际库标记。 */
export async function openGithubEnvironment(root: string, head: string): Promise<LocalEnvironment> {
  const target = githubTarget()
  const checkout = await resolveCheckout(root)
  const assertCurrent = async () => {
    if (
      JSON.stringify(githubTarget()) !== JSON.stringify(target) ||
      checkout.root !== (await realpath(process.env.GITHUB_WORKSPACE!))
    )
      throw new Error('System GitHub 运行环境已变化')
    const { stdout } = await exec('git', ['rev-parse', 'HEAD'], { cwd: checkout.root })
    if (!/^[a-f0-9]{40}$/.test(head) || stdout.trim() !== head)
      throw new Error('System GitHub 版本不符')
    const services = await ciSeedServices()
    if (services.length !== 3 || services.some((service) => service.status !== 'running'))
      throw new Error('System GitHub 服务未就绪')
  }
  await assertCurrent()
  return Object.freeze({
    root: checkout.root,
    head,
    worktreeId: checkout.worktreeId,
    ...target,
    services: [],
    assertCurrent,
  })
}
