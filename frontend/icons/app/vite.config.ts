import { readFile } from 'node:fs/promises'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

import react from '@vitejs/plugin-react'
import { defineConfig, type Plugin } from 'vite'

import { logoAssets } from '../scripts/logo-assets.ts'
import { readReports } from './server/reports.ts'
import { readSources } from './server/sources.ts'

const root = fileURLToPath(new URL('../../../', import.meta.url))
const prefix = 'virtual:gallery-sources/'
const resolvedPrefix = '\0' + prefix
const moduleKeys = ['logos', 'providers', 'hub', 'hubSources'] as const

function galleryData(): Plugin {
  let sources: ReturnType<typeof readSources> | undefined
  const read = () => (sources ??= readSources(root))
  return {
    name: 'groupher-icons-gallery-data',
    resolveId: (id) => (moduleKeys.some((key) => id === prefix + key) ? '\0' + id : undefined),
    async load(id) {
      const key = moduleKeys.find((name) => id === resolvedPrefix + name)
      return key ? `export default ${JSON.stringify((await read())[key])}` : undefined
    },
    async generateBundle() {
      const result = await read()
      const assets = [...result.assets]
      const batchSize = 32
      for (let offset = 0; offset < assets.length; offset += batchSize) {
        const batch = assets.slice(offset, offset + batchSize)
        const bodies = await Promise.all(batch.map(([, file]) => readFile(file)))
        for (const [index, [url]] of batch.entries()) {
          this.emitFile({ type: 'asset', fileName: url.slice(1), source: bodies[index] })
        }
      }
    },
    configureServer(server) {
      const directories = [
        'frontend/icons/providers',
        'frontend/icons/site',
        'frontend/icons/logos',
      ].map((directory) => path.join(root, directory))
      server.watcher.add(directories)
      server.watcher.on('all', (_event, file) => {
        if (!directories.some((directory) => file.startsWith(directory + path.sep))) return
        sources = undefined
        for (const key of moduleKeys) {
          const module = server.moduleGraph.getModuleById(resolvedPrefix + key)
          if (module) server.moduleGraph.invalidateModule(module)
        }
      })
      server.middlewares.use((request, response, next) => {
        const pathname = request.url?.split('?')[0] ?? ''
        if (request.method !== 'GET') return next()
        if (pathname === '/health') {
          response.setHeader('Content-Type', 'text/plain; charset=utf-8')
          response.end('OK')
          return
        }
        if (pathname === '/gallery-audit') {
          void read()
            .then((result) => readReports(root, result))
            .then((report) => {
              response.setHeader('Content-Type', 'application/json; charset=utf-8')
              response.setHeader('Cache-Control', 'private, no-store')
              response.end(JSON.stringify(report))
            }, next)
          return
        }
        if (!pathname.startsWith('/gallery-assets/')) return next()
        void read()
          .then(async (result) => {
            const filename = result.assets.get(pathname)
            if (!filename) {
              response.statusCode = 404
              response.end()
              return
            }
            const body = await readFile(filename)
            response.setHeader(
              'Content-Type',
              pathname.endsWith('.txt') ? 'text/plain; charset=utf-8' : 'image/svg+xml',
            )
            response.setHeader('Content-Security-Policy', "default-src 'none'; sandbox")
            response.setHeader('X-Content-Type-Options', 'nosniff')
            response.end(body)
          })
          .catch(next)
      })
    },
  }
}

const rootHost = process.env.DEV_HUB_PUBLIC_ROOT || 'groupher.localhost'
export default defineConfig(({ command }) => ({
  logLevel: command === 'build' ? 'warn' : 'info',
  plugins: [react(), galleryData(), logoAssets()],
  publicDir: false,
  server: {
    port: process.env.PORT ? Number(process.env.PORT) : undefined,
    strictPort: true,
    allowedHosts: [`icons.${rootHost}`, rootHost],
    fs: { deny: ['.env', '.env.*', '*.{crt,pem}', '**/.git/**', '**/.playwright/**'] },
  },
}))
