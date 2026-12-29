import { bindings, defineConfig } from 'cf/config'

const observability = {
  enabled: true,
  logs: { headSamplingRate: 1 },
  traces: { enabled: true, headSamplingRate: 0.01 },
} as const

export default defineConfig(({ mode }) => {
  const production = mode === 'production'
  if (mode !== 'production' && mode !== 'development') {
    throw new Error('Workspace supports only development and production modes.')
  }

  return {
    worker: {
      name: production ? 'workspace' : 'workspace-dev',
      compatibilityDate: '2026-08-06',
      compatibilityFlags: production
        ? ['nodejs_compat', 'global_fetch_strictly_public']
        : ['nodejs_compat'],
      entrypoint: './src/server.tsx',
      workersDev: true,
      // The long hostname must run canonicalization before static assets match.
      ...(production ? { assets: { runWorkerFirst: true } } : {}),
      observability,
      ...(production ? { domains: ['ws.groupher.com', 'workspace.groupher.com'] } : {}),
      env: {
        ...(production ? { WORKSPACE_ASSETS: bindings.assets() } : {}),
        WORKSPACE_DEFAULT_COMMUNITY: bindings.text(
          process.env.WORKSPACE_DEFAULT_COMMUNITY || (production ? 'dev' : 'home'),
        ),
        IMPORT_APP_ENDPOINT: bindings.text(
          production
            ? 'https://import.groupher.com'
            : process.env.IMPORT_APP_ENDPOINT || 'http://127.0.0.1:8001',
        ),
        GRAPHQL_ENDPOINT: production
          ? bindings.text('https://api.groupher.com/graphql')
          : bindings.text(
              process.env.GRAPHQL_ENDPOINT || 'http://api.groupher.localhost:4001/graphql',
            ),
        IMPORT_SERVICE_AUTH_RESOURCE: bindings.text('https://import.groupher.com/internal'),
        IMPORT_SERVICE_AUTH_SCOPES: bindings.text('docs:import:proxy'),
        SERVICE_AUTH_CLIENT_ID: bindings.text(
          production
            ? 'workspace-import-production'
            : process.env.SERVICE_AUTH_CLIENT_ID || 'workspace-development',
        ),
        SERVICE_AUTH_CLIENT_SECRET: bindings.secret(),
        SERVICE_AUTH_ISSUER: production
          ? bindings.text('https://auth.groupher.com')
          : bindings.text(process.env.SERVICE_AUTH_ISSUER || 'http://127.0.0.1:3004'),
        SERVICE_AUTH_JWKS_URL: production
          ? bindings.text('https://auth.groupher.com/.well-known/jwks.json')
          : bindings.text(
              process.env.SERVICE_AUTH_JWKS_URL || 'http://127.0.0.1:3004/.well-known/jwks.json',
            ),
        SERVICE_AUTH_TOKEN_ENDPOINT: production
          ? bindings.text('https://auth.groupher.com/oauth2/token')
          : bindings.text(
              process.env.SERVICE_AUTH_TOKEN_ENDPOINT || 'http://127.0.0.1:3004/oauth2/token',
            ),
      },
    },
  }
})
