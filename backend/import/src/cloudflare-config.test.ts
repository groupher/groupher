import { afterEach, expect, it, vi } from 'vitest'

vi.mock('cf/config', () => ({
  defineConfig: (config: unknown) => config,
  bindings: {
    text: (value: string) => value,
    secret: () => 'secret-binding',
    r2: (value: unknown) => value,
    workflow: (value: unknown) => value,
  },
  exports: { workflow: (value: unknown) => value },
}))

import config from '../cloudflare.config'

afterEach(() => vi.unstubAllEnvs())

it('keeps isolated development calls inside the assigned environment and production bindings canonical', () => {
  const managed = {
    PHOENIX_GRAPHQL_ENDPOINT: 'http://127.0.0.1:14001/graphql',
    SERVICE_AUTH_ISSUER: 'https://auth.groupher-feature.localhost',
    SERVICE_AUTH_JWKS_URL: 'http://127.0.0.1:13004/.well-known/jwks.json',
    SERVICE_AUTH_TOKEN_ENDPOINT: 'http://127.0.0.1:13004/oauth2/token',
    DOCUMENT_CONVERTER_APP_ENDPOINT: 'http://127.0.0.1:18000',
  }
  for (const [key, value] of Object.entries(managed)) vi.stubEnv(key, value)
  const factory = config as unknown as (options: { mode: string }) => {
    worker: { env: Record<string, string> }
  }
  expect(factory({ mode: 'development' }).worker.env).toMatchObject(managed)
  expect(factory({ mode: 'production' }).worker.env).toMatchObject({
    PHOENIX_GRAPHQL_ENDPOINT: 'https://api.groupher.com/graphql',
    SERVICE_AUTH_ISSUER: 'https://auth.groupher.com',
    SERVICE_AUTH_JWKS_URL: 'https://auth.groupher.com/.well-known/jwks.json',
    SERVICE_AUTH_TOKEN_ENDPOINT: 'https://auth.groupher.com/oauth2/token',
    DOCUMENT_CONVERTER_APP_ENDPOINT: 'https://converter.groupher.com',
  })
})
