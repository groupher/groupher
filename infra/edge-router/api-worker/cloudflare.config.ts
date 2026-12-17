import { bindings, defineConfig } from 'cf/config'

export const graphqlRateLimits = {
  API_IP_RATE_LIMITER: bindings.rateLimit({
    namespace: '9001005',
    simple: { limit: 120, period: 10 },
  }),
  API_TOKEN_RATE_LIMITER: bindings.rateLimit({
    namespace: '9001006',
    simple: { limit: 60, period: 60 },
  }),
}

export default defineConfig(({ mode }) => {
  if (mode !== 'api-production' && mode !== 'api-prestage') {
    throw new Error(`Unsupported API Worker mode: ${mode}`)
  }
  return {
    worker: {
      name: 'groupher-api',
      compatibilityDate: '2026-08-06',
      compatibilityFlags: ['nodejs_compat'],
      entrypoint: '../src/api.ts',
      domains: mode === 'api-production' ? ['api.groupher.com'] : undefined,
      workersDev: false,
      previewUrls: false,
      observability: {
        enabled: true,
        logs: { headSamplingRate: 1, invocationLogs: false },
      },
      env: {
        ...graphqlRateLimits,
        API_TOKEN_ORIGIN_SECRET: bindings.secret(),
      },
    },
  }
})
