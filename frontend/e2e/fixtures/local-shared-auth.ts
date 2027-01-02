import { execFile } from 'node:child_process'
import { promisify } from 'node:util'

import { verifyManagedDatabase } from '../../../local/dev-hub/src/server/database-ready'
import {
  readRegisteredRun,
  readRegisteredState,
} from '../../../local/dev-hub/src/server/environment-registry'
import { isolatedServiceDefinitions } from '../../../local/dev-hub/src/server/isolated-service-definitions'
import {
  prepareLocalEnvironment,
  resolveLocalEnvironment,
} from '../../../local/dev-hub/src/server/local-environment'
import { readServiceLocalEnvironment } from '../../../local/dev-hub/src/server/service-environment'
import { SERVICE_DEFINITIONS } from '../../../local/dev-hub/src/server/services'
import { registryRoot } from '../../../local/dev-hub/src/server/storage-paths'
import { resolveCheckout } from '../../../local/dev-hub/src/server/worktree-identity'
import { openLocalEnvironment } from '../../../scenarios/support/environment/local'
import { localSharedAuthDomain } from '../ci/inbox-local-admission.mjs'
import { repoRoot } from './seed'

/** 只读取当前受管Auth配置；不改Cookie、服务环境或登出行为。 */
export async function sharedLocalCookieDomain(sites: { community: string; workspace: string }) {
  if (process.env.CI === 'true') throw new Error('本地共享登录拒绝CI入口')
  const checkout = await resolveCheckout(repoRoot)
  const { stdout } = await promisify(execFile)('git', ['rev-parse', 'HEAD'], { cwd: repoRoot })
  const environment = await openLocalEnvironment(repoRoot, stdout.trim())
  const directory = registryRoot()
  const registration = await readRegisteredState(directory, checkout)
  const run = await readRegisteredRun(directory, checkout)
  if (!registration || !run?.servicePorts) throw new Error('本地共享登录缺少受管登记')
  const database = await verifyManagedDatabase(repoRoot, 'dev')
  const definition = isolatedServiceDefinitions(
    SERVICE_DEFINITIONS,
    registration.environment.slug,
    run.servicePorts,
    database,
  ).find((service) => service.id === 'auth')!
  const state = await prepareLocalEnvironment(repoRoot)
  const overrides = await readServiceLocalEnvironment(definition, repoRoot)
  const authDomain = { ...resolveLocalEnvironment('auth', state, definition).env, ...overrides }
    .AUTH_COOKIE_DOMAIN
  const domain = localSharedAuthDomain(
    { ...checkout, head: stdout.trim() },
    environment,
    sites,
    authDomain,
    repoRoot,
  )
  await environment.assertCurrent()
  return domain as string
}
