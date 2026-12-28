import { execFile } from 'node:child_process'
import { join } from 'node:path'
import { promisify } from 'node:util'

import {
  localTestUsersSecret,
  prepareLocalEnvironment,
} from '../../../local/dev-hub/src/server/local-environment'
import { openGithubEnvironment } from '../../../scenarios/support/environment/github'
import { repoRoot } from './seed'

/** 仅在已准入的托管库，为本轮收件人准备显式提及偏好。 */
export async function enableInboxMentions(run: string) {
  const environment = await openGithubEnvironment(repoRoot, process.env.SCENARIO_HEAD ?? '')
  const state = await prepareLocalEnvironment(environment.root)
  try {
    await promisify(execFile)(
      'mix',
      [
        'run',
        '--no-start',
        '--no-compile',
        '../../frontend/e2e/fixtures/inbox-preferences.exs',
        run,
      ],
      {
        cwd: join(environment.root, 'backend/api'),
        env: { ...process.env, LOCAL_TEST_USERS_SECRET: localTestUsersSecret(state) },
        timeout: 30_000,
      },
    )
  } catch {
    throw new Error('托管收件箱偏好准备失败')
  }
}
