// @vitest-environment node
import { afterEach, expect, it, vi } from 'vitest'

vi.mock('cf/config', () => ({
  bindings: {
    text: (value: string) => value,
    secret: () => 'secret-binding',
    rateLimit: (value: unknown) => value,
  },
  defineConfig: (value: unknown) => value,
  triggers: { fetch: (value: unknown) => value },
}))

afterEach(() => vi.unstubAllEnvs())

it('keeps production Auth Worker destinations when local values are inherited', async () => {
  vi.stubEnv('MCP_RESOURCE', undefined)
  vi.stubEnv('PHOENIX_MCP_GRAPHQL', undefined)
  vi.stubEnv('AUTH_URL', 'https://auth.groupher-feature.localhost')
  vi.stubEnv('AUTH_COOKIE_DOMAIN', '.groupher-feature.localhost')
  vi.stubEnv('PHOENIX_GRAPHQL_ENDPOINT', 'http://127.0.0.1:14001/graphiql')
  vi.stubEnv('SERVICE_AUTH_ISSUER', 'https://auth.groupher-feature.localhost')
  const { default: config } = await import('../cloudflare.config')
  const { worker } = config({ mode: 'production', isPreview: false })
  expect(() => config({ mode: 'preview', isPreview: true })).toThrow('Unsupported Auth Worker mode')
  expect(worker.name).toBe('auth')
  expect(worker.previewUrls).toBe(false)
  expect(worker.env.AUTH_URL).toBe('https://auth.groupher.com')
  expect(worker.env.AUTH_COOKIE_DOMAIN).toBe('.groupher.com')
  expect(worker.env.PHOENIX_GRAPHQL_ENDPOINT).toBe('https://api.groupher.com/graphiql')
  expect(worker.env.SERVICE_AUTH_ISSUER).toBe('https://auth.groupher.com')
  expect(worker.env).not.toHaveProperty('MCP_OAUTH_PROOF_JWK')
  expect(worker.env).not.toHaveProperty('SERVICE_AUTH_CLIENTS_JSON_MCP')
})

it('requires both production MCP routes before exposing Auth delegation bindings', async () => {
  const { default: config } = await import('../cloudflare.config')
  const options = { mode: 'production', isPreview: false } as const
  vi.stubEnv('MCP_RESOURCE', 'https://mcp.groupher.com/mcp')
  vi.stubEnv('PHOENIX_MCP_GRAPHQL', undefined)
  expect(() => config(options)).toThrow('Production MCP requires')
  vi.stubEnv('PHOENIX_MCP_GRAPHQL', 'http://127.0.0.1:4001/mcp/graphql')
  expect(() => config(options)).toThrow('Production MCP requires')
  vi.stubEnv('PHOENIX_MCP_GRAPHQL', 'https://api.groupher.com/mcp/graphql')
  const { worker } = config(options)
  expect(worker.env).toMatchObject({
    MCP_OAUTH_PROOF_ISSUER: 'https://mcp.groupher.com',
    MCP_OAUTH_PROOF_JWK: 'secret-binding',
    SERVICE_AUTH_CLIENTS_JSON_MCP: 'secret-binding',
  })
  expect(worker.env.SERVICE_TOKEN_RATE_LIMITER).toMatchObject({
    simple: { limit: 10, period: 60 },
  })
  expect(JSON.parse(String(worker.env.SERVICE_AUTH_RESOURCES_JSON))).toMatchObject({
    'https://api.groupher.com/mcp/graphql': 'phoenix:mcp-graphql',
    'https://api.groupher.com/internal/observer/mcp-calls': 'phoenix:mcp-observer',
    'https://api.groupher.com/auth': 'phoenix:auth-api',
  })
})
