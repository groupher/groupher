import { afterEach, expect, it, vi } from 'vitest'

import config from '../cloudflare.config'

vi.mock('cf/config', () => ({
  bindings: {
    hyperdrive: (value: unknown) => value,
    secret: () => 'secret',
    text: (value: string) => value,
    versionMetadata: () => 'version-metadata',
  },
  defineConfig: (value: unknown) => value,
  triggers: { scheduled: (value: unknown) => value },
}))

afterEach(() => vi.unstubAllEnvs())

const productionOrigin = 'https://api.groupher.com'

it.each([
  undefined,
  new URL('graphiql', productionOrigin).href,
  new URL('graphiql/graphql', productionOrigin).href,
  'http://localhost:4001/graphql',
  new URL('other', productionOrigin).href,
  'https://preview.groupher.com/graphql',
])('pins the production GraphQL endpoint with an inherited value of %s', (endpoint) => {
  vi.stubEnv('PHOENIX_GRAPHQL_ENDPOINT', endpoint)

  const { worker } = config({ mode: 'production', isPreview: false })

  expect(worker.env.PHOENIX_GRAPHQL_ENDPOINT).toBe('https://api.groupher.com/graphql')
})

it.each([
  [undefined, 'http://127.0.0.1:4001/graphql'],
  ['http://127.0.0.1:14001/graphql', 'http://127.0.0.1:14001/graphql'],
])('allows a local GraphQL endpoint override of %s in development', (endpoint, expected) => {
  vi.stubEnv('PHOENIX_GRAPHQL_ENDPOINT', endpoint)

  const { worker } = config({ mode: 'development', isPreview: false })

  expect(worker.env.PHOENIX_GRAPHQL_ENDPOINT).toBe(expected)
})
