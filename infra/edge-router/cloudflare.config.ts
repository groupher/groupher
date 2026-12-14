import { isIP } from 'node:net'

import { bindings, defineConfig, triggers } from 'cf/config'

const observability = {
  enabled: true,
  logs: { headSamplingRate: 1 },
  traces: { enabled: true, headSamplingRate: 0.01 },
} as const

export default defineConfig(({ mode }) => {
  if (mode !== 'development' && mode !== 'production') {
    throw new Error(`Unsupported Edge Router Worker mode: ${mode}`)
  }

  const local = mode === 'development'
  const mcpResource = process.env.MCP_RESOURCE || ''
  const mcpUrl = mcpResource ? new URL(mcpResource) : undefined
  if (
    mcpUrl &&
    (mcpUrl.protocol !== 'https:' ||
      mcpUrl.pathname !== '/mcp' ||
      mcpUrl.href !== mcpUrl.origin + '/mcp' ||
      ['groupher.com', 'www.groupher.com', 'api.groupher.com', 'auth.groupher.com'].includes(
        mcpUrl.hostname,
      ))
  ) {
    throw new Error('MCP_RESOURCE must be an HTTPS URL ending in /mcp')
  }

  const mcpAccess = local ? 'public' : process.env.MCP_ACCESS || 'disabled'
  const mcpAllowedIps = (process.env.MCP_ALLOWED_IPS || '').split(',').map((ip) => ip.trim())
  if (!['disabled', 'restricted', 'public'].includes(mcpAccess)) {
    throw new Error('MCP_ACCESS must be disabled, restricted or public')
  }
  if (!local && mcpAccess !== 'disabled' && mcpResource !== 'https://mcp.groupher.com/mcp') {
    throw new Error('MCP access requires the registered production MCP_RESOURCE')
  }
  if (mcpAccess === 'restricted' && mcpAllowedIps.some((ip) => !isIP(ip))) {
    throw new Error('Restricted MCP access requires MCP_ALLOWED_IPS with individual IP addresses')
  }

  return {
    worker: {
      name: local ? 'edge-router-local' : 'edge-router',
      compatibilityDate: '2026-08-06',
      compatibilityFlags: ['nodejs_compat'],
      entrypoint: 'src/index.ts',
      workersDev: local,
      previewUrls: false,
      observability: local ? undefined : observability,
      triggers: local
        ? undefined
        : [
            triggers.fetch({
              pattern: 'groupher.com/*',
              zone: 'bd0b41b1b0c3775bd45228dda8567d93',
            }),
            ...(mcpUrl
              ? [
                  triggers.fetch({
                    pattern: mcpUrl.hostname + '/*',
                    zone: 'bd0b41b1b0c3775bd45228dda8567d93',
                  }),
                ]
              : []),
            triggers.fetch({
              pattern: 'www.groupher.com/*',
              zone: 'bd0b41b1b0c3775bd45228dda8567d93',
            }),
          ],
      env: {
        API_TOKEN_RATE_LIMITER: bindings.rateLimit({
          namespace: '9001004',
          simple: { limit: 60, period: 60 },
        }),
        API_TOKEN_ORIGIN_SECRET: local ? bindings.text('') : bindings.secret(),
        API_SITE: bindings.text(
          process.env.API_SITE || (local ? 'http://127.0.0.1:4001' : 'https://api.groupher.com'),
        ),
        PRESS_PUBLIC_DISABLED: bindings.text(
          local ? 'false' : process.env.PRESS_PUBLIC_DISABLED || 'true',
        ),
        CUSTOM_DOMAIN_COMMUNITIES: bindings.text(process.env.CUSTOM_DOMAIN_COMMUNITIES || '{}'),
        NODE_ENV: bindings.text(local ? 'development' : 'production'),
        LANDING: bindings.worker({ worker: 'landing' }),
        COMMUNITY: bindings.worker({ worker: 'community' }),
        AUTH: bindings.worker({ worker: 'auth' }),
        MCP_RESOURCE: bindings.text(mcpResource),
        MCP_ACCESS: bindings.text(mcpAccess),
        MCP_ALLOWED_IPS: bindings.text(mcpAccess === 'restricted' ? mcpAllowedIps.join(',') : ''),
        MCP: bindings.worker({ worker: local ? 'groupher-mcp-local' : 'groupher-mcp' }),
        PRESS: bindings.worker({
          worker: local ? 'press-local' : 'press',
          exportName: 'Public',
        }),
        CF_VERSION_METADATA: bindings.versionMetadata(),
      },
    },
  }
})
