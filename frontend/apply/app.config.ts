import path from 'node:path'
import { fileURLToPath } from 'node:url'

import { cloudflare } from '@cloudflare/vite-plugin'
import { createVgpuWgslVitePlugin } from '@groupher/frontend-core/vgpu-vite'
import tailwindcss from '@tailwindcss/vite'
import { tanstackStart } from '@tanstack/react-start/plugin/vite'
import { redact } from '@tanstack/redact/vite'
import viteReact from '@vitejs/plugin-react'
import { defineConfig } from 'vite'

import { observeIconBundle } from '../icons/scripts/bundle-build-plugin.ts'
import { logoAssets } from '../icons/scripts/logo-assets.ts'
import { reactIcons } from '../icons/scripts/react-icons-vite.mjs'
import { inlineSiteGlyphs } from '../icons/scripts/site-build.ts'

const applyRoot = path.dirname(fileURLToPath(import.meta.url))
const repoRoot = path.join(applyRoot, '../..')

export default defineConfig({
  // Managed local runs consume Hub-injected values, not project dotenv files.
  envDir: process.env.DEV_HUB_MANAGED_ENVIRONMENT === 'true' ? false : undefined,
  base: process.env.NODE_ENV === 'production' ? 'https://apply.groupher.com/' : '/',
  define: {
    'process.env.NEXT_PUBLIC_AUTH_ENDPOINT': JSON.stringify(process.env.NEXT_PUBLIC_AUTH_ENDPOINT),
  },
  publicDir: path.join(applyRoot, 'public'),
  resolve: {
    alias: {
      'react-compiler-runtime': '@tanstack/redact/compiler-runtime',
      'use-sync-external-store/shim/index.js': '@tanstack/redact',
    },
    tsconfigPaths: true,
  },
  server: {
    port: Number.parseInt(process.env.PORT || '3006', 10),
    strictPort: true,
    allowedHosts: ['apply.groupher.localhost', 'groupher.localhost'],
    ws: {
      protocol: 'wss',
      host: 'groupher.localhost',
      clientPort: 443,
      path: '__apply_hmr',
    },
    fs: { allow: [repoRoot] },
  },
  ssr: { noExternal: true },
  plugins: [
    reactIcons(),
    logoAssets({ publishSprite: false }),
    observeIconBundle('apply'),
    inlineSiteGlyphs({ localFactory: true, publishLicense: true }),
    ...(process.env.E2E_AUTH_STACK === '1'
      ? []
      : [cloudflare({ viteEnvironment: { name: 'ssr' }, types: { includeRuntime: false } })]),
    tanstackStart({ router: { basepath: '/apply' } }),
    createVgpuWgslVitePlugin(),
    viteReact(),
    redact(),
    tailwindcss(),
  ],
})
