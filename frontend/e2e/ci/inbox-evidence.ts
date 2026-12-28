import { execFile } from 'node:child_process'
import { join } from 'node:path'
import { promisify } from 'node:util'

import {
  localTestUsersSecret,
  prepareLocalEnvironment,
} from '../../../local/dev-hub/src/server/local-environment'
import { openGithubEnvironment } from '../../../scenarios/support/environment/github'
import { repoRoot } from '../fixtures/seed'

/** Keep only the bounded state projection, never the subprocess output or credentials. */
export async function inboxEvidence(run: string, mention: string, reply: string) {
  if (process.env.CI !== 'true' || process.env.SCENARIO_INBOX !== '1') return
  try {
    const environment = await openGithubEnvironment(repoRoot, process.env.SCENARIO_HEAD ?? '')
    const state = await prepareLocalEnvironment(environment.root)
    const { stdout } = await promisify(execFile)(
      'mix',
      [
        'run',
        '--no-start',
        '--no-compile',
        '../../frontend/e2e/ci/inbox-evidence.exs',
        run,
        mention,
        reply,
      ],
      {
        cwd: join(environment.root, 'backend/api'),
        env: { ...process.env, LOCAL_TEST_USERS_SECRET: localTestUsersSecret(state) },
        timeout: 20_000,
      },
    )
    const report = stdout.match(/^INBOX_EVIDENCE:(\{.*\})$/m)?.[1]
    if (report) return JSON.parse(report)
  } catch {
    // Preserve the original browser failure when the isolated audit is unavailable.
  }
  return { status: 'unavailable' }
}
