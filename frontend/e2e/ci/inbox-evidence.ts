import { execFile } from 'node:child_process'
import { join } from 'node:path'
import { promisify } from 'node:util'

import { verifyManagedDatabase } from '../../../local/dev-hub/src/server/database-ready'
import {
  readRegisteredState,
  readRegisteredRun,
} from '../../../local/dev-hub/src/server/environment-registry'
import { isolatedServiceDefinitions } from '../../../local/dev-hub/src/server/isolated-service-definitions'
import {
  localTestUsersSecret,
  prepareLocalEnvironment,
  resolveLocalEnvironment,
  createSpawnEnvironment,
} from '../../../local/dev-hub/src/server/local-environment'
import { SERVICE_DEFINITIONS } from '../../../local/dev-hub/src/server/services'
import { registryRoot } from '../../../local/dev-hub/src/server/storage-paths'
import { resolveCheckout } from '../../../local/dev-hub/src/server/worktree-identity'
import { openGithubEnvironment } from '../../../scenarios/support/environment/github'
import { openLocalEnvironment } from '../../../scenarios/support/environment/local'
import { repoRoot } from '../fixtures/seed'
import { localInboxTarget } from './inbox-local-admission.mjs'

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
  const ci = process.env.CI === 'true'
  if (ci && process.env.SCENARIO_INBOX !== '1') return
  const deadline = performance.now() + timeout
  try {
    const identity = await resolveCheckout(repoRoot)
    const { stdout: head } = await promisify(execFile)('git', ['rev-parse', 'HEAD'], {
      cwd: repoRoot,
    })
    const checkout = { ...identity, head: head.trim() }
    const environment = ci
      ? await openGithubEnvironment(repoRoot, process.env.SCENARIO_HEAD ?? '')
      : await openLocalEnvironment(repoRoot, checkout.head)
    const state = await prepareLocalEnvironment(environment.root)
    const localTarget = ci ? undefined : localInboxTarget(checkout, environment, repoRoot)
    let managed: Record<string, string> = {}
    if (!ci) {
      const directory = registryRoot()
      const [registered, run, database] = await Promise.all([
        readRegisteredState(directory, identity),
        readRegisteredRun(directory, identity),
        verifyManagedDatabase(repoRoot, 'dev'),
      ])
      if (!run?.servicePorts) throw Error('Local observation service allocation missing')
      const definition = isolatedServiceDefinitions(
        SERVICE_DEFINITIONS,
        registered.environment.slug,
        run.servicePorts,
        database,
      ).find((service) => service.id === 'phoenix')!
      managed = createSpawnEnvironment(
        definition,
        process.env,
        resolveLocalEnvironment('phoenix', state, definition),
      )
    }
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
        env: {
          ...(ci ? process.env : managed),
          ...(localTarget
            ? { DB_NAME: localTarget.database, DB_HOST: '127.0.0.1', DB_PORT: '5432' }
            : {}),
          LOCAL_TEST_USERS_SECRET: localTestUsersSecret(state),
          ...(localTarget
            ? { INBOX_LOCAL_OBSERVATION: JSON.stringify(localTarget), MIX_ENV: 'dev' }
            : {}),
        },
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
