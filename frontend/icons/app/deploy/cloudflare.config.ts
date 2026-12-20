import { bindings, defineConfig } from 'cf/config'

export default defineConfig(({ mode }) => {
  const preview = mode === 'preview'
  return {
    worker: {
      name: preview ? 'icons-platform-preview' : 'icons-gallery',
      entrypoint: '../../distribution/gallery-worker.ts',
      compatibilityDate: '2026-12-15',
      workersDev: preview,
      previewUrls: preview,
      ...(preview ? {} : { domains: ['icons.groupher.com'] }),
      assets: { notFoundHandling: 'none' },
      env: {
        ASSETS: bindings.assets(),
        ICON_ASSETS: bindings.r2({ name: preview ? 'groupher-icons-preview' : 'groupher-icons' }),
      },
    },
  }
})
