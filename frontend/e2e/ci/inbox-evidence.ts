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
  return readEvidence([run, mention, reply], 20_000)
}

export async function privateEditEvidence(
  run: string,
  command: string,
  member: string,
  condition: string,
  message: string,
  deadline: number,
) {
  const proof = await readEvidence(
    [run, 'private-edit', command, member, condition, message],
    deadline - performance.now(),
    true,
  )
  return proof?.merged === true
}

/** 用例结束后的一次有界只读快照；缺失证据不替代原业务断言。 */
export async function notificationTimeline(run: string, command: string, message?: string) {
  return (
    (await readEvidence([run, 'timeline', command, message ?? '0'], 20_000)) ?? {
      status: 'disabled',
    }
  )
}

async function readEvidence(args: string[], timeout: number, waitForMerge = false) {
  if (process.env.CI !== 'true' || process.env.SCENARIO_INBOX !== '1') return
  const deadline = performance.now() + timeout
  try {
    const environment = await openGithubEnvironment(repoRoot, process.env.SCENARIO_HEAD ?? '')
    const state = await prepareLocalEnvironment(environment.root)
    const remaining = Math.floor(deadline - performance.now())
    if (remaining <= 0) return { status: 'timeout' }
    const { stdout } = await promisify(execFile)(
      'mix',
      [
        'run',
        '--no-start',
        '--no-compile',
        '../../frontend/e2e/ci/inbox-evidence.exs',
        ...args,
        ...(waitForMerge ? [String(remaining)] : []),
      ],
      {
        cwd: join(environment.root, 'backend/api'),
        env: { ...process.env, LOCAL_TEST_USERS_SECRET: localTestUsersSecret(state) },
        timeout: remaining,
      },
    )
    const report = stdout.match(/^INBOX_EVIDENCE:(\{.*\})$/m)?.[1]
    if (report) return JSON.parse(report)
  } catch {
    // Preserve the original browser failure when the isolated audit is unavailable.
  }
  return { status: 'unavailable' }
}
