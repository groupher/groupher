import { bindings, defineConfig } from 'cf/config'

export default defineConfig({
  worker: {
    name: 'icons-release-probe',
    entrypoint: '../release-probe-worker.ts',
    compatibilityDate: '2026-12-15',
    workersDev: true,
    previewUrls: false,
    env: { ICON_ASSETS: bindings.r2({ name: 'groupher-icons' }) },
  },
})
