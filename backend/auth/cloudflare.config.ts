/**
 * Defines the Auth Worker routes and bindings.
 *
 * cf CLI -> Auth Worker -> OAuth and session endpoints
 */
import { bindings, defineConfig, triggers } from 'cf/config'

export default defineConfig(({ mode }) => {
  if (mode !== 'production') throw new Error(`Unsupported Auth Worker mode: ${mode}`)

  const mcpResource = process.env.MCP_RESOURCE
  const phoenixMcp = process.env.PHOENIX_MCP_GRAPHQL
  if (
    (mcpResource || phoenixMcp) &&
    (mcpResource !== 'https://mcp.groupher.com' ||
      phoenixMcp !== 'https://api.groupher.com/mcp/graphql')
  ) {
    throw new Error('Production MCP requires its registered Auth callback and Phoenix resource')
  }

  const serviceResources = {
    'https://api.groupher.com/assets': 'phoenix:assets-api',
    'https://api.groupher.com/auth': 'phoenix:auth-api',
    'https://api.groupher.com/import': 'phoenix:import-api',
    'https://api.groupher.com/content-publisher': 'phoenix:content-publisher-api',
    'https://api.groupher.com/cms-maintenance': 'phoenix:cms-maintenance',
    'https://api.groupher.com/press': 'phoenix:press-api',
    'https://assets.groupher.com/internal': 'assets-hub:internal-api',
    'https://import.groupher.com/internal': 'import:internal-api',
    'https://import.groupher.com/internal/import/dispatch': 'worker:import-api',
    'https://press.groupher.com/internal': 'press:internal-api',
    ...(phoenixMcp
      ? {
          [phoenixMcp]: 'phoenix:mcp-graphql',
          [new URL('/internal/monitor/mcp-calls', phoenixMcp).href]: 'phoenix:mcp-monitor',
        }
      : {}),
  }

  return {
    worker: {
      name: 'auth',
      compatibilityDate: '2026-07-31',
      compatibilityFlags: ['nodejs_compat'],
      entrypoint: 'src/worker.ts',
      workersDev: false,
      previewUrls: false,
      observability: {
        enabled: true,
        logs: { headSamplingRate: 1 },
        traces: { enabled: true, headSamplingRate: 0.01 },
      },
      triggers: [
        triggers.fetch({
          pattern: 'auth.groupher.com/*',
          zone: 'bd0b41b1b0c3775bd45228dda8567d93',
        }),
      ],
      env: {
        AUTH_URL: bindings.text('https://auth.groupher.com'),
        AUTH_COOKIE_DOMAIN: bindings.text('.groupher.com'),
        SERVICE_AUTH_ISSUER: bindings.text('https://auth.groupher.com'),
        SERVICE_AUTH_RESOURCES_JSON: bindings.text(JSON.stringify(serviceResources)),
        ...(mcpResource
          ? {
              MCP_OAUTH_PROOF_ISSUER: bindings.text(new URL(mcpResource).origin),
              MCP_OAUTH_PROOF_JWK: bindings.secret(),
              SERVICE_AUTH_CLIENTS_JSON_MCP: bindings.secret(),
            }
          : {}),
        SERVICE_AUTH_TOKEN_TTL_SECONDS: bindings.text('600'),
        SERVICE_AUTH_TOKEN_ENDPOINT: bindings.text('https://auth.groupher.com/oauth2/token'),
        PHOENIX_GRAPHQL_ENDPOINT: bindings.text('https://api.groupher.com/graphql'),
        NODE_ENV: bindings.text('production'),
        AUTH_GITHUB_ID: bindings.secret(),
        AUTH_GITHUB_SECRET: bindings.secret(),
        // Provision Linux DO secrets separately when enabling that provider.
        NEXTAUTH_SECRET: bindings.secret(),
        SERVICE_AUTH_CLIENTS_JSON: bindings.secret(),
        SERVICE_AUTH_CLIENTS_JSON_WORKERS: bindings.secret(),
        SERVICE_AUTH_CLIENTS_JSON_IMPORT: bindings.secret(),
        SERVICE_AUTH_CLIENTS_JSON_MAINTENANCE: bindings.secret(),
        SERVICE_AUTH_CLIENTS_JSON_ADDITIONS: bindings.secret(),
        SERVICE_AUTH_CLIENTS_JSON_EXTRA: bindings.secret(),
        SERVICE_AUTH_CLIENT_ID: bindings.secret(),
        SERVICE_AUTH_CLIENT_SECRET: bindings.secret(),
        SERVICE_AUTH_SIGNING_JWK: bindings.secret(),
        AUTH_OAUTH_RATE_LIMITER: bindings.rateLimit({
          namespace: '9001003',
          simple: { limit: 30, period: 60 },
        }),
        AUTH_REFRESH_RATE_LIMITER: bindings.rateLimit({
          namespace: '9001001',
          simple: { limit: 10, period: 60 },
        }),
        SERVICE_TOKEN_RATE_LIMITER: bindings.rateLimit({
          namespace: '9001002',
          simple: { limit: 10, period: 60 },
        }),
      },
    },
  }
})
