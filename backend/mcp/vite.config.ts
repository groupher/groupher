import { cloudflare } from '@cloudflare/vite-plugin'
import { defineConfig } from 'vite'

export default defineConfig({
  envDir: process.env.DEV_HUB_MANAGED_ENVIRONMENT === 'true' ? false : undefined,
  plugins: [
    cloudflare({
      types: { includeRuntime: false },
      persistState: process.env.DEV_HUB_WORKER_STATE_DIR
        ? { path: process.env.DEV_HUB_WORKER_STATE_DIR }
        : undefined,
    }),
  ],
  server: {
    host: '127.0.0.1',
    port: Number(process.env.PORT || 8795),
    strictPort: true,
    allowedHosts: [`mcp.${process.env.DEV_HUB_PUBLIC_ROOT || 'groupher.localhost'}`],
  },
})
