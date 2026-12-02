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
        PRESS: bindings.worker({
          worker: local ? 'press-local' : 'press',
          exportName: 'Public',
        }),
        CF_VERSION_METADATA: bindings.versionMetadata(),
      },
    },
  }
})
