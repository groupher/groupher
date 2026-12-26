import { execFile } from 'node:child_process'
import { join } from 'node:path'
import { promisify } from 'node:util'

import {
  localTestUsersSecret,
  prepareLocalEnvironment,
} from '../../../local/dev-hub/src/server/local-environment.ts'
import { openGithubEnvironment } from '../../support/environment/github.ts'

const exec = promisify(execFile)

/** 独占 job 中只读核对实际数据库；不主动调用消费者。 */
export async function assertDrained(articleId: string, community: string, phase: 'vote' | 'undo') {
  const environment = await openGithubEnvironment(process.cwd(), process.env.SCENARIO_HEAD ?? '')
  const state = await prepareLocalEnvironment(environment.root)
  try {
    await exec(
      'mix',
      [
        'run',
        '--no-start',
        '../../scenarios/system/interactions/post-upvote-audit.exs',
        articleId,
        community,
        phase,
      ],
      {
        cwd: join(environment.root, 'backend/api'),
        env: { ...process.env, LOCAL_TEST_USERS_SECRET: localTestUsersSecret(state) },
        timeout: 38_000,
      },
    )
  } catch (error) {
    const diagnostic = (error as { stdout?: string }).stdout?.match(/^BS3_AUDIT:([a-z_]+)$/m)?.[1]
    throw new Error(`Post 后台核对失败：${diagnostic ?? 'audit_unavailable'}`)
  }
}
