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
})
