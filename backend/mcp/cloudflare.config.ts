import { bindings, defineConfig, exports as workerExports } from 'cf/config'

import { productionBindings } from './scripts/production-config.mjs'

export default defineConfig(({ mode }) => {
  const local = mode === 'development'
  const name = local ? 'groupher-mcp-local' : 'groupher-mcp'
  const production = local ? undefined : productionBindings()
  const localVars = {
    MCP_INSIGHTS_ENABLED: process.env.MCP_INSIGHTS_ENABLED ?? 'true',
    MCP_INSIGHTS_FEEDBACK_ENABLED: process.env.MCP_INSIGHTS_FEEDBACK_ENABLED ?? 'true',
    ...Object.fromEntries(
      [
        'MCP_RESOURCE',
        'MCP_AUTH_SIGN_IN_URL',
        'PHOENIX_BROWSER_GRAPHQL',
        'PHOENIX_MCP_GRAPHQL',
        'SERVICE_AUTH_TOKEN_ENDPOINT',
        'SERVICE_AUTH_CLIENT_ID',
        'SERVICE_AUTH_ISSUER',
        'SERVICE_AUTH_JWKS_URL',
        'MCP_INSIGHTS_ENDPOINT',
      ].map((key) => [key, process.env[key] || '']),
    ),
  }
  return {
    worker: {
      name,
      entrypoint: local ? 'src/worker-local.ts' : 'src/worker.ts',
      compatibilityDate: '2026-11-25',
      ...(!local ? { workersDev: false, previewUrls: false } : {}),
      env: {
        ...Object.fromEntries(
          Object.entries(production?.vars || localVars).map(([key, value]) => [
            key,
            bindings.text(value),
          ]),
        ),
        OAUTH_KV: bindings.kv({ id: production?.kvId || '63629bc5d1124f7ba9565871beb713607' }),
        MCP_TOKENS: bindings.durableObject({ worker: name, exportName: 'McpTokens' }),
        SERVICE_AUTH_CLIENT_SECRET: bindings.secret(),
        ...(local
          ? {
              MCP_PROOF_PRIVATE_JWK_B64: bindings.secret(),
              MCP_LOCAL_PROVISION_TOKEN: bindings.secret(),
            }
          : { MCP_PROOF_PRIVATE_JWK: bindings.secret() }),
      },
      exports: { McpTokens: workerExports.durableObject({ storage: 'sqlite' }) },
    },
  }
})
