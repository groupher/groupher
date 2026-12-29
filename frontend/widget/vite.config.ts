import { readFile } from 'node:fs/promises'
import { resolve } from 'node:path'

import tailwindcss from '@tailwindcss/vite'
import { type Plugin } from 'vite'
import { defineConfig } from 'vitest/config'

import { observeIconBundle } from '../icons/scripts/bundle-build-plugin.ts'
import { reactIcons } from '../icons/scripts/react-icons-vite.mjs'

const widgetRoot = import.meta.dirname

const publicLoaderDuringDevelopment = (): Plugin => ({
  name: 'groupher-widget-public-loader',
  configureServer(server) {
    server.middlewares.use('/v1.js', (_request, response) => {
      response.statusCode = 200
      response.setHeader('Content-Type', 'text/javascript; charset=utf-8')
      response.end(`
        ;(function () {
          var script = document.currentScript
          import(new URL('src/loader/install.ts', script.src).href).then(function (module) {
            module.installWidget(script, '/src/main.ts')
          }).catch(function (error) {
            console.error('[Groupher Widget] Unable to load the development loader.', error)
          })
        })()
      `)
    })
  },
})

const wireRuntimeAssetIntoLoader = (): Plugin => ({
  name: 'groupher-widget-runtime-asset',
  generateBundle(_options, bundle) {
    const chunks = Object.values(bundle).filter((output) => output.type === 'chunk')
    const loader = chunks.find((chunk) => chunk.name === 'loader')
    const runtime = chunks.find((chunk) => chunk.name === 'runtime')
    if (!loader || !runtime) throw new Error('Widget loader and runtime chunks are required.')

    loader.code = loader.code.replace('assets/widget-runtime.00000000.js', runtime.fileName)
  },
})

export default defineConfig(({ command }) => ({
  // Managed local runs consume Hub-injected values, not project dotenv files.
  envDir: process.env.DEV_HUB_MANAGED_ENVIRONMENT === 'true' ? false : undefined,
  root: widgetRoot,
  server: {
    cors: true,
  },
  define: {
    __WIDGET_RUNTIME_ASSET_PATH__: JSON.stringify(
      command === 'serve' ? '/src/main.ts' : 'assets/widget-runtime.00000000.js',
    ),
  },
  plugins: [
    reactIcons(),
    observeIconBundle('widget'),
    {
      name: 'groupher-widget-icon-license',
      async generateBundle() {
        this.emitFile({
          type: 'asset',
          fileName: 'icons/licenses/Site.txt',
          source: await readFile(
            new URL('../icons/generated/react/site/LICENSE.txt', import.meta.url),
          ),
        })
      },
    },
    publicLoaderDuringDevelopment(),
    tailwindcss(),
    wireRuntimeAssetIntoLoader(),
  ],
  build: {
    emptyOutDir: true,
    manifest: true,
    outDir: resolve(widgetRoot, 'dist'),
    rollupOptions: {
      input: {
        demo: resolve(widgetRoot, 'demo/index.html'),
        loader: resolve(widgetRoot, 'src/loader/index.ts'),
        runtime: resolve(widgetRoot, 'src/main.ts'),
      },
      output: {
        // The classic loader shares the host's global lexical environment.
        banner: (chunk) => (chunk.name === 'loader' ? ';(() => {' : ''),
        footer: (chunk) => (chunk.name === 'loader' ? '})();' : ''),
        assetFileNames: 'assets/[name].[hash:8][extname]',
        chunkFileNames: 'assets/[name].[hash:8].js',
        entryFileNames: (chunk) => {
          if (chunk.name === 'loader') return 'v1.js'
          if (chunk.name === 'runtime') return 'assets/widget-runtime.[hash:8].js'
          return 'assets/[name].[hash:8].js'
        },
      },
    },
    sourcemap: true,
    target: 'es2022',
    cssTarget: ['chrome111', 'safari16.4', 'firefox128'],
  },
  test: {
    environment: 'jsdom',
    include: ['test/**/*.test.ts'],
  },
}))
