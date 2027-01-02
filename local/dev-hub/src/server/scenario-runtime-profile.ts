import { randomBytes } from 'node:crypto'
import { lstat, mkdir, readFile, realpath, rename, rm, writeFile } from 'node:fs/promises'
import path from 'node:path'

import { databaseTargetForEnvironment, type TDatabaseTarget } from './database-ownership.ts'
import { verifyManagedDatabase } from './database-ready.ts'
import { readRegisteredState } from './environment-registry.ts'
import {
  assertLocalEnvironmentAllowed,
  localEnvironmentPaths,
  withLocalEnvironmentLock,
} from './local-environment.ts'
import type { TServiceDefinition } from './services.ts'
import { registryRoot } from './storage-paths.ts'
import { resolveCheckout } from './worktree-identity.ts'

const PROFILE = 'isolated-browser-scenarios-v1'
const ENVIRONMENT = {
  EVENT_HUB_LIVE_SCOPES: 'direct_mentions,post_subscriptions,search,interaction',
  EVENT_HUB_LIVE_TOPICS: 'true',
  SEARCH_ARTIMENTS_ENABLED: 'false',
  SEARCH_WRITER_GENERATION: '2',
  SEARCH_WRITER_ENVIRONMENT: 'isolated',
  ALGOLIA_APPLICATION_ID: 'isolated',
  ALGOLIA_INDEX_NAME: 'artiments',
} as const

type TAuthority = { root: string; worktreeId: string; database: TDatabaseTarget }
type TAuthorityReader = (root: string, requireDatabase: boolean) => Promise<TAuthority>
type TProfile = TAuthority & { version: 1; profile: typeof PROFILE }
const fileFor = (root: string) =>
  path.join(localEnvironmentPaths(root).directory, 'scenario-runtime.json')

export function scenarioRuntimeAuthority(
  identity: { root: string; worktreeId: string; isMainWorktree: boolean },
  registered: { root: string; worktreeId: string; role: 'primary' | 'secondary'; slug: string },
  database: TDatabaseTarget,
): TAuthority {
  if (
    identity.isMainWorktree ||
    registered.role !== 'secondary' ||
    registered.root !== identity.root ||
    registered.worktreeId !== identity.worktreeId
  )
    throw new Error('Scenario runtime profiles require a registered secondary checkout.')
  const expected = databaseTargetForEnvironment(registered, 'dev')
  if (
    database.hostname !== expected.hostname ||
    database.port !== expected.port ||
    database.database !== expected.database ||
    database.worktreeId !== identity.worktreeId ||
    database.purpose !== 'dev' ||
    database.run !== undefined
  )
    throw new Error('Scenario runtime profiles require the checkout-owned development database.')
  return { root: identity.root, worktreeId: identity.worktreeId, database }
}

async function authority(root: string, requireDatabase: boolean): Promise<TAuthority> {
  const identity = await resolveCheckout(root)
  const directory = registryRoot()
  const { environment } = await readRegisteredState(directory, identity)
  const expected = databaseTargetForEnvironment(environment, 'dev')
  const database = requireDatabase
    ? await verifyManagedDatabase(identity.root, 'dev', directory)
    : expected
  return scenarioRuntimeAuthority(identity, environment, database)
}

async function read(root: string): Promise<TProfile | null> {
  const file = fileFor(root)
  const metadata = await lstat(file).catch((error: NodeJS.ErrnoException) => {
    if (error.code === 'ENOENT') return null
    throw error
  })
  if (!metadata) return null
  if (
    !metadata.isFile() ||
    metadata.isSymbolicLink() ||
    metadata.size > 4096 ||
    !(await realpath(file)).startsWith(`${await realpath(root)}${path.sep}`)
  )
    throw new Error('Invalid scenario runtime profile file.')
  const value = JSON.parse(await readFile(file, 'utf8')) as TProfile
  if (
    !value ||
    typeof value !== 'object' ||
    Array.isArray(value) ||
    Object.keys(value).sort().join() !==
      ['version', 'profile', 'root', 'worktreeId', 'database'].sort().join() ||
    value.version !== 1 ||
    value.profile !== PROFILE
  )
    throw new Error('Invalid scenario runtime profile manifest.')
  return value
}

function assertMatches(value: TProfile, target: TAuthority): void {
  if (
    value.root !== target.root ||
    value.worktreeId !== target.worktreeId ||
    !value.database ||
    Object.keys(value.database).sort().join() !==
      ['hostname', 'port', 'database', 'worktreeId', 'purpose'].sort().join() ||
    ['hostname', 'port', 'database', 'worktreeId', 'purpose'].some(
      (key) =>
        value.database[key as keyof TDatabaseTarget] !==
        target.database[key as keyof TDatabaseTarget],
    )
  )
    throw new Error('Scenario runtime profile ownership or database drift.')
}

/** 仅固定的隔离Browser配置；不扩展服务的通用可编辑环境变量。 */
export async function runScenarioRuntimeProfile(
  args: string[],
  root: string,
  environment: NodeJS.ProcessEnv = process.env,
  readAuthority: TAuthorityReader = authority,
) {
  assertLocalEnvironmentAllowed(environment)
  if (environment.CI === 'true')
    throw new Error('Scenario runtime profiles are local-secondary only.')
  if (args.length !== 1 || !['enable', 'disable', 'status'].includes(args[0]))
    throw new Error('Usage: pnpm devhub scenario-profile enable | disable | status')
  const target = await readAuthority(root, args[0] === 'enable')
  const current = await read(root)
  if (current) assertMatches(current, target)
  if (args[0] !== 'status') {
    const directory = localEnvironmentPaths(root).directory
    await mkdir(directory, { recursive: true, mode: 0o700 })
    if (
      (await lstat(directory)).isSymbolicLink() ||
      !(await realpath(directory)).startsWith(`${await realpath(root)}${path.sep}`)
    )
      throw new Error('Invalid scenario runtime configuration directory.')
    await withLocalEnvironmentLock(root, async () => {
      if (args[0] === 'disable') await rm(fileFor(root), { force: true })
      else {
        const temporary = `${fileFor(root)}.${randomBytes(8).toString('hex')}.tmp`
        try {
          await writeFile(temporary, JSON.stringify({ version: 1, profile: PROFILE, ...target }), {
            flag: 'wx',
            mode: 0o600,
          })
          await rename(temporary, fileFor(root))
        } finally {
          await rm(temporary, { force: true })
        }
      }
    })
  }
  const enabled = args[0] === 'enable' || (args[0] === 'status' && Boolean(current))
  return {
    profile: PROFILE,
    enabled,
    serviceId: 'phoenix',
    database: target.database.database,
    appliesOn: 'next-start',
    environment: enabled ? ENVIRONMENT : {},
  }
}

/** 每次启动重验secondary、真实数据库marker及服务目标，过期配置失败关闭。 */
export async function scenarioRuntimeEnvironment(
  definition: TServiceDefinition,
  root: string,
  environment: NodeJS.ProcessEnv = process.env,
  readAuthority: TAuthorityReader = authority,
): Promise<Record<string, string>> {
  if (definition.id !== 'phoenix') return {}
  const current = await read(root)
  if (!current) return {}
  assertLocalEnvironmentAllowed(environment)
  if (environment.CI === 'true')
    throw new Error('Scenario runtime profiles are local-secondary only.')
  const target = await readAuthority(root, true)
  assertMatches(current, target)
  const configured = definition.localEnvironment?.env || {}
  if (
    configured.DB_NAME !== target.database.database ||
    configured.DB_HOST !== target.database.hostname ||
    configured.DB_PORT !== String(target.database.port)
  )
    throw new Error('Scenario runtime profile does not match the secondary Phoenix target.')
  return { ...ENVIRONMENT }
}
