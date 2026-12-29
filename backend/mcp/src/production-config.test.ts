import { execFileSync } from 'node:child_process'
import { fileURLToPath, pathToFileURL } from 'node:url'

import { expect, it } from 'vitest'

const script = fileURLToPath(new URL('../scripts/production-config.mjs', import.meta.url))
const environment = {
  MCP_RESOURCE: 'https://mcp.example/',
  MCP_AUTH_SIGN_IN_URL: 'https://auth.example/api/auth/signin',
  PHOENIX_BROWSER_GRAPHQL: 'https://api.example/graphql',
  PHOENIX_MCP_GRAPHQL: 'https://api.example/mcp/graphql',
  SERVICE_AUTH_TOKEN_ENDPOINT: 'https://auth.example/oauth2/token',
  SERVICE_AUTH_CLIENT_ID: 'fixture-mcp',
  MCP_OAUTH_KV_ID: '1234567890abcdef1234567890abcdef',
}
const generate = (extra: Record<string, string> = {}) =>
  execFileSync(
    process.execPath,
    [
      '--eval',
      `import { productionBindings } from ${JSON.stringify(pathToFileURL(script).href)}; console.log(JSON.stringify(productionBindings()))`,
    ],
    {
      env: { ...environment, ...extra },
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'pipe'],
    },
  )

it('emits independent health verification and default diagnostic target for production Workers', () => {
  const config = JSON.parse(generate())
  expect(config.vars).toMatchObject({
    SERVICE_AUTH_ISSUER: 'https://auth.example',
    SERVICE_AUTH_JWKS_URL: 'https://auth.example/.well-known/jwks.json',
    MCP_INSIGHTS_ENDPOINT: 'https://api.example/internal/monitor/mcp-calls',
  })
  const custom = JSON.parse(generate({ MCP_INSIGHTS_ENDPOINT: 'https://console.example/calls' }))
  expect(custom.vars.MCP_INSIGHTS_ENDPOINT).toBe('https://console.example/calls')
  expect(custom.vars.PHOENIX_MCP_GRAPHQL).toBe(environment.PHOENIX_MCP_GRAPHQL)
})

it('rejects non-production and credential-bearing diagnostic destinations', () => {
  for (const destination of [
    'http://remote.example/calls',
    'https://localhost/calls',
    'https://user:private@console.example/calls',
    'https://console.example/calls?',
    'https://console.example/calls#',
  ]) {
    expect(() => generate({ MCP_INSIGHTS_ENDPOINT: destination })).toThrow()
  }
})
