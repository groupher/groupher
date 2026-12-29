import { bindings, defineConfig } from 'cf/config'

export default defineConfig({
  worker: {
    name: 'groupher-review-ai',
    entrypoint: 'src/index.ts',
    compatibilityDate: '2026-10-03',
    observability: { enabled: true, logs: { headSamplingRate: 1 } },
    env: {
      AI: bindings.ai({ dev: { remote: true } }),
      REVIEW_BOT_TOKEN: bindings.secret(),
    },
  },
})
