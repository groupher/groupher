import { afterEach, expect, test, vi } from 'vitest'

vi.mock('./checkout-guard', () => ({ assertLegacyE2ECheckout: vi.fn() }))

async function loadConfig(app: string) {
  vi.resetModules()
  vi.stubEnv('E2E_APP', app)
  vi.stubEnv('CI', undefined)
  vi.stubEnv('E2E_BASE_URL', undefined)
  vi.stubEnv('WORKSPACE_E2E_PORT', '3103')
  vi.stubEnv('MOCK_GRAPHQL_PORT', '4107')
  vi.stubEnv('MOCK_GRAPHQL_PATH', '/fixtures/graphql')
  return (await import('./playwright.config')).default
}

afterEach(() => vi.unstubAllEnvs())

test('Workspace checks loopback health and keeps the product host for browsers', async () => {
  const config = await loadConfig('workspace')
  const servers = Array.isArray(config.webServer) ? config.webServer : [config.webServer]
  expect(servers.some((server) => server?.url === 'http://127.0.0.1:3103/health')).toBe(true)
  expect(config.use?.baseURL).toBe('http://ws.groupher.localhost:3103')
})

test.each(['workspace', 'community-ssr'])(
  '%s uses the configured Mock path and port',
  async (app) => {
    const config = await loadConfig(app)
    const servers = Array.isArray(config.webServer) ? config.webServer : [config.webServer]
    const appServer = servers.at(-1)
    expect(appServer?.command).toContain('GRAPHQL_ENDPOINT=http://localhost:4107/fixtures/graphql')
  },
)

test('Auth stack clients use the configured Mock path on the Auth fixture listener', async () => {
  const config = await loadConfig('auth')
  const servers = Array.isArray(config.webServer) ? config.webServer : [config.webServer]
  expect(servers.slice(1)).toHaveLength(3)
  for (const server of servers.slice(1)) {
    expect(server?.command).toContain('GRAPHQL_ENDPOINT=http://127.0.0.1:4104/fixtures/graphql')
  }
})

test.each(['workspace-api-tokens', 'community'])(
  '%s keeps the real Phoenix endpoint',
  async (app) => {
    const config = await loadConfig(app)
    const servers = Array.isArray(config.webServer) ? config.webServer : [config.webServer]
    expect(servers[0]?.url).toBe('http://127.0.0.1:4001/health')
    expect(servers[1]?.command).toContain('GRAPHQL_ENDPOINT=http://127.0.0.1:4001/graphql')
  },
)
