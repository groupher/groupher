import { bindings, defineConfig } from 'cf/config'

import { graphqlRateLimits } from './cloudflare.config.ts'

export default defineConfig({
  worker: {
    name: 'groupher-api-test',
    compatibilityDate: '2026-08-06',
    compatibilityFlags: ['nodejs_compat'],
    entrypoint: '../src/api.ts',
    env: {
      ...graphqlRateLimits,
      API_TOKEN_ORIGIN_SECRET: bindings.text('fixture-proof'),
    },
  },
})
