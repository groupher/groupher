import path from 'node:path'
import { fileURLToPath } from 'node:url'

import { cloudflare } from '@cloudflare/vite-plugin'
import { createVgpuWgslVitePlugin } from '@groupher/frontend-core/vgpu-vite'
import tailwindcss from '@tailwindcss/vite'
import { tanstackStart } from '@tanstack/react-start/plugin/vite'
import { redact } from '@tanstack/redact/vite'
import viteReact from '@vitejs/plugin-react'
import { defineConfig } from 'vite'

import { observeScenarioBundle } from '../../scripts/scenarios/bundle/observe.mts'
import { observeIconBundle } from '../icons/scripts/bundle-build-plugin.ts'
import { logoAssets } from '../icons/scripts/logo-assets.ts'
import { reactIcons } from '../icons/scripts/react-icons-vite.mjs'
import { inlineSiteGlyphs } from '../icons/scripts/site-build.ts'

const communityRoot = path.dirname(fileURLToPath(import.meta.url))
const repoRoot = path.join(communityRoot, '../..')
const communityPort = Number.parseInt(process.env.PORT || '3007', 10)
const isDevelopment = process.env.NODE_ENV !== 'production'
const localRoot =
  isDevelopment &&
  process.env.DEV_HUB_MANAGED_ENVIRONMENT === 'true' &&
  /^groupher-[a-z0-9]+(?:-[a-z0-9]+)*\.localhost$/.test(process.env.DEV_HUB_PUBLIC_ROOT || '')
    ? process.env.DEV_HUB_PUBLIC_ROOT
    : undefined
const localCommunityHost = localRoot ? `community.${localRoot}` : 'community.groupher.localhost'
const eagerlyLoadedRouteIds = new Set(['/$community', '/$community/post/_layout'])

export default defineConfig({
  // Managed local runs consume Hub-injected values, not project dotenv files.
  envDir: process.env.DEV_HUB_MANAGED_ENVIRONMENT === 'true' ? false : undefined,
  base: process.env.NODE_ENV === 'production' ? 'https://community.groupher.com/' : '/',
  define: {
    'process.env.NEXT_PUBLIC_WORKSPACE_SITE_URL': JSON.stringify(
      process.env.NEXT_PUBLIC_WORKSPACE_SITE_URL ||
        (isDevelopment
          ? `https://ws.${localRoot || 'groupher.localhost'}`
          : 'https://ws.groupher.com'),
    ),
    'process.env.NEXT_PUBLIC_AUTH_ENDPOINT': JSON.stringify(process.env.NEXT_PUBLIC_AUTH_ENDPOINT),
  },
  publicDir: path.join(communityRoot, 'public'),
  resolve: {
    alias: {
      'react-compiler-runtime': '@tanstack/redact/compiler-runtime',
      'use-sync-external-store/shim/index.js': '@tanstack/redact',
    },
    tsconfigPaths: true,
  },
  server: {
    port: communityPort,
    strictPort: true,
    allowedHosts: localRoot
      ? [localCommunityHost, localRoot]
      : ['community.groupher.localhost', 'groupher.localhost'],
    ws: {
      protocol: isDevelopment ? 'ws' : 'wss',
      host: localCommunityHost,
      clientPort: isDevelopment ? communityPort : 443,
      path: '__community_hmr',
    },
    fs: { allow: [repoRoot] },
  },
  ssr: { noExternal: process.env.E2E_AUTH_STACK === '1' ? ['@groupher/tooltip'] : true },
  plugins: [
    reactIcons(),
    logoAssets({ publishSprite: false }),
    observeIconBundle('community'),
    ...(process.env.SCENARIO_BUNDLE_GRAPH
      ? [observeScenarioBundle(process.env.SCENARIO_BUNDLE_GRAPH, repoRoot, 'community')]
      : []),
    inlineSiteGlyphs({ publishLicense: true }),
    ...(process.env.E2E_AUTH_STACK === '1'
      ? []
      : [cloudflare({ viteEnvironment: { name: 'ssr' }, types: { includeRuntime: false } })]),
    tanstackStart({
      router: {
        codeSplittingOptions: {
          splitBehavior: ({ routeId }) => (eagerlyLoadedRouteIds.has(routeId) ? [] : undefined),
        },
      },
    }),
    createVgpuWgslVitePlugin(),
    viteReact(),
    redact(),
    tailwindcss(),
  ],
})
