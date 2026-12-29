import { cloudflareTest } from '@cloudflare/vitest-plugin'
import { defineConfig } from 'vite'

export default defineConfig({
  plugins: [cloudflareTest({ config: './api-worker/cloudflare.test.config.ts' })],
  test: {
    fsModuleCache: false,
    include: ['api-worker/**/*.worker.test.ts'],
  },
})
