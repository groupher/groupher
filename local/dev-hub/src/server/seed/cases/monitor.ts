import { createHash } from 'node:crypto'
import { fstatSync, writeFileSync } from 'node:fs'

import type { runBusinessOperation } from '../graphql.ts'

const guests = ['only-mcp', 'no-access', 'platform-api-only'] as const
export type MonitorAlias = 'owner' | (typeof guests)[number]

/** 仅供 Monitor worker 使用。保持邀请、接受、授权顺序及每个操作者的真实身份。 */
export async function prepareMonitor(
  run: string,
  phoenix: URL,
  local: Parameters<typeof runBusinessOperation>[4],
  business: typeof runBusinessOperation,
) {
  const other = `monitor-${createHash('sha256').update(run).digest('hex').slice(0, 12)}-other`
  const tokens: [MonitorAlias, string][] = []
  const login = async (alias: MonitorAlias) => {
    const { accessToken } = await local({ command: 'user.login', alias })
    if (
      typeof accessToken !== 'string' ||
      !accessToken ||
      /\s/.test(accessToken) ||
      tokens.some(([, value]) => value === accessToken)
    )
      throw new Error('Missing or invalid monitor session')
    tokens.push([alias, accessToken])
    return accessToken
  }
  for (const alias of ['owner', ...guests]) await local({ command: 'user.create', alias })
  await local({ command: 'user.grant', alias: 'owner', community: 'home', role: 'lord' })
  await local({
    command: 'user.grant',
    alias: 'owner',
    scope: 'global',
    permissions: {
      'community.create': true,
      'mcp.insights.read': true,
      'mcp.insights.manage': true,
      'logger.platform.read': true,
      'api.monitor.platform.read': true,
    },
  })
  const owner = await login('owner')
  for (const alias of guests) {
    const key = `monitor-${alias}`
    const permission = alias === 'only-mcp' ? 'mcp.community.read' : 'dashboard.theme.update'
    await business(
      'admin.invite',
      { run, community: 'home', by: 'owner', to: alias, key, permissions: { [permission]: true } },
      owner,
      phoenix,
      local,
    )
    const token = await login(alias)
    await business('admin.accept', { run, as: alias, invite: key }, token, phoenix, local)
  }
  await local({
    command: 'user.grant',
    alias: 'platform-api-only',
    scope: 'global',
    permissions: { 'api.monitor.platform.read': true },
  })
  await business(
    'community.create',
    { run, owner: 'owner', slug: other, title: 'Monitor scope isolation' },
    owner,
    phoenix,
    local,
  )
  return tokens
}

async function services() {
  const { ciSeedServices } = await import('../ci.ts')

  if (process.env.CI === 'true') return ciSeedServices()
  const { resolveHubRoute } = await import('../../hub-route.ts')
  const { runHubCommand } = await import('../../cli.ts')
  const { REPO_ROOT } = await import('../../services.ts')
  const { registryRoot } = await import('../../storage-paths.ts')
  const { assertLocalTestTarget } = await import('../../local-test-command.ts')
  const route = await resolveHubRoute(REPO_ROOT, registryRoot(), process.env.DEV_HUB_URL)
  assertLocalTestTarget(route.origin)
  return (await runHubCommand(['status'], fetch, route.origin, async () => route)) as Array<{
    id: string
    status: string
    localUrl?: string
  }>
}

// 会话只通过 worker 私有管道交付，禁止作为普通 Seed 命令打印。
if (import.meta.main) {
  try {
    const run = process.argv[2]
    const pipe = fstatSync(3)
    if (
      !/^e2e-monitor-[a-f0-9]{8}-[a-f0-9]$/.test(run ?? '') ||
      !(pipe.isFIFO() || pipe.isSocket())
    )
      throw new Error()
    const { localTestUsersSecret, prepareLocalEnvironment } =
      await import('../../local-environment.ts')
    const { localFixtureEndpoint } = await import('../../local-test-command.ts')
    const { REPO_ROOT } = await import('../../services.ts')
    const { localSeedRequest, runBusinessOperation } = await import('../graphql.ts')
    const status = await services()
    if (!status.some((service) => service.id === 'phoenix' && service.status === 'running'))
      throw new Error()
    const phoenix = new URL('/graphql', localFixtureEndpoint(status))
    const secret = localTestUsersSecret(await prepareLocalEnvironment())
    const result = await prepareMonitor(
      run,
      phoenix,
      (body) => localSeedRequest(phoenix, secret, run, body),
      runBusinessOperation,
    )
    writeFileSync(3, JSON.stringify({ environment: REPO_ROOT, run, result }))
  } catch {
    process.exitCode = 1
  }
}
