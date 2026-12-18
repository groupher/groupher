import { bindings, defineConfig } from 'cf/config'

export default defineConfig({
  worker: {
    name: 'groupher-api-test',
    compatibilityDate: '2026-08-06',
    compatibilityFlags: ['nodejs_compat'],
    entrypoint: '../src/api.ts',
    env: {
      // Use small quotas so CI scheduling cannot stretch the burst across a rate window.
      API_IP_RATE_LIMITER: bindings.rateLimit({
        namespace: '9001005',
        simple: { limit: 3, period: 10 },
      }),
      API_TOKEN_RATE_LIMITER: bindings.rateLimit({
        namespace: '9001006',
        simple: { limit: 2, period: 60 },
      }),
      API_TOKEN_ORIGIN_SECRET: bindings.text('fixture-proof'),
    },
  },
})
