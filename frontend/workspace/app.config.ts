import path from 'node:path'
import { fileURLToPath } from 'node:url'

import { cloudflare } from '@cloudflare/vite-plugin'
import { createVgpuWgslVitePlugin } from '@groupher/frontend-core/vgpu-vite'
import tailwindcss from '@tailwindcss/vite'
import { tanstackStart } from '@tanstack/react-start/plugin/vite'
import { redact } from '@tanstack/redact/vite'
import viteReact from '@vitejs/plugin-react'
import { defineConfig, type Plugin } from 'vite'

import { observeScenarioBundle } from '../../scripts/scenarios/bundle/observe.mts'
import { observeIconBundle } from '../icons/scripts/bundle-build-plugin.ts'
import { logoAssets } from '../icons/scripts/logo-assets.ts'
import { reactIcons } from '../icons/scripts/react-icons-vite.mjs'
import { inlineSiteGlyphs } from '../icons/scripts/site-build.ts'
import { buildAuthEndpoint } from './build-auth-endpoint.ts'
import { canonicalWorkspaceResponse, isWorkspaceAlias } from './src/server/workspace-host'

const workspaceRoot = path.dirname(fileURLToPath(import.meta.url))
const repoRoot = path.join(workspaceRoot, '../..')
const workspacePort = Number.parseInt(process.env.PORT || '3005', 10)
const isDevelopment = process.env.NODE_ENV !== 'production'
const isProductionBuild = !isDevelopment || process.env.CLOUDFLARE_ENV === 'production'
const localRoot =
  isDevelopment &&
  process.env.DEV_HUB_MANAGED_ENVIRONMENT === 'true' &&
  /^groupher-[a-z0-9]+(?:-[a-z0-9]+)*\.localhost$/.test(process.env.DEV_HUB_PUBLIC_ROOT || '')
    ? process.env.DEV_HUB_PUBLIC_ROOT
    : undefined
const localWorkspaceHost = localRoot ? `ws.${localRoot}` : 'ws.groupher.localhost'

// Intercept alias requests before Vite's static assets and development endpoints.
const workspaceCanonicalHost: Plugin = {
  name: 'workspace-canonical-host',
  enforce: 'pre',
  configureServer(server) {
    server.middlewares.use((req, res, next) => {
      const host = req.headers.host
      if (!host || !req.url) return next()

      if (!isWorkspaceAlias(host.split(':')[0].toLowerCase())) return next()
      const protocol = req.headers['x-forwarded-proto'] === 'https' ? 'https' : 'http'
      const url = new URL(`${protocol}://${host}`)
      const relative = new URL(req.url, url)
      url.pathname = relative.pathname
      url.search = relative.search
      const headers = new Headers()
      for (const [name, value] of Object.entries(req.headers)) {
        if (typeof value === 'string') headers.set(name, value)
      }
      const response = canonicalWorkspaceResponse({
        url: url.href,
        method: req.method ?? 'GET',
        headers,
      })
      if (!response) return next()

      res.statusCode = response.status
      for (const [name, value] of response.headers) res.setHeader(name, value)
      res.end()
    })
  },
}

export default defineConfig({
  // Managed local runs consume Hub-injected values, not project dotenv files.
  envDir: process.env.DEV_HUB_MANAGED_ENVIRONMENT === 'true' ? false : undefined,
  base: process.env.NODE_ENV === 'production' ? 'https://ws.groupher.com/' : '/',
  define: {
    'process.env.NEXT_PUBLIC_WORKSPACE_SITE_URL': JSON.stringify(
      process.env.NEXT_PUBLIC_WORKSPACE_SITE_URL ||
        (isDevelopment
          ? `https://ws.${localRoot || 'groupher.localhost'}`
          : 'https://ws.groupher.com'),
    ),
    'process.env.NEXT_PUBLIC_WIDGET_LOADER_URL': JSON.stringify(
      isProductionBuild
        ? 'https://groupher.com/widget/v1.js'
        : `https://${localRoot || 'groupher.localhost'}/widget/v1.js`,
    ),
    'process.env.NEXT_PUBLIC_AUTH_ENDPOINT': JSON.stringify(
      buildAuthEndpoint(process.env.NEXT_PUBLIC_AUTH_ENDPOINT, isProductionBuild),
    ),
  },
  publicDir: path.join(workspaceRoot, 'public'),
  resolve: {
    alias: {
      ...(process.env.E2E_AUTH_STACK === '1'
        ? { 'cloudflare:workers': path.join(workspaceRoot, 'src/server/cloudflare-workers.e2e.ts') }
        : {}),
      'react-compiler-runtime': '@tanstack/redact/compiler-runtime',
      'use-sync-external-store/shim/index.js': '@tanstack/redact',
    },
    tsconfigPaths: true,
  },
  server: {
    port: workspacePort,
    strictPort: true,
    allowedHosts: localRoot
      ? [localWorkspaceHost, `workspace.${localRoot}`, localRoot]
      : ['ws.groupher.localhost', 'workspace.groupher.localhost', 'groupher.localhost'],
    ws: {
      protocol: isDevelopment ? 'ws' : 'wss',
      host: localWorkspaceHost,
      clientPort: isDevelopment ? workspacePort : 443,
      path: '__workspace_hmr',
    },
    fs: {
      allow: [repoRoot],
    },
  },
  ssr: { noExternal: process.env.E2E_AUTH_STACK === '1' ? ['@groupher/tooltip'] : true },
  plugins: [
    workspaceCanonicalHost,
    ...(process.env.SCENARIO_BUNDLE_GRAPH
      ? [observeScenarioBundle(process.env.SCENARIO_BUNDLE_GRAPH, repoRoot, 'workspace')]
      : []),
    reactIcons(),
    logoAssets({ publishSprite: false }),
    observeIconBundle('workspace'),
    inlineSiteGlyphs({ localFactory: true, publishLicense: true }),
    ...(process.env.E2E_AUTH_STACK === '1'
      ? []
      : [cloudflare({ viteEnvironment: { name: 'ssr' }, types: { includeRuntime: false } })]),
    tanstackStart(),
    createVgpuWgslVitePlugin(),
    viteReact(),
    redact(),
    tailwindcss(),
  ],
})
