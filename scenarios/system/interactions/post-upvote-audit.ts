import { execFile } from 'node:child_process'
import { writeFile } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import { promisify } from 'node:util'

import {
  localTestUsersSecret,
  prepareLocalEnvironment,
} from '../../../local/dev-hub/src/server/local-environment.ts'
import { openGithubEnvironment } from '../../support/environment/github.ts'

const exec = promisify(execFile)

/** 独占 job 中核对存储与授权后的收件箱读回，不主动调用消费者。 */
export async function assertDrained(articleId: string, community: string, phase: 'vote' | 'undo') {
  let stage = 'environment'
  try {
    const environment = await openGithubEnvironment(process.cwd(), process.env.SCENARIO_HEAD ?? '')
    stage = 'local-credentials'
    const state = await prepareLocalEnvironment(environment.root)
    stage = 'mix'
    await exec(
      'mix',
      [
        'run',
        '--no-start',
        '--no-compile',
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
    const { stdout = '', stderr = '' } = error as { stdout?: string; stderr?: string }
    const diagnostic = [...stdout.matchAll(/^BS3_AUDIT:([a-z_]+)$/gm)].at(-1)?.[1]
    const failure = stderr.match(
      /\*\* \((CompileError|FunctionClauseError|MatchError|ArgumentError|Ecto.QueryError|Postgrex.Error|KeyError|UndefinedFunctionError)\)/,
    )?.[1]
    await writeFile(
      join(dirname(process.env.SCENARIO_SAMPLE!), `${phase}-audit-failure.json`),
      JSON.stringify({ phase, stage, diagnostic, failure }),
    )
    throw new Error('Post 后台核对失败')
  }
}
