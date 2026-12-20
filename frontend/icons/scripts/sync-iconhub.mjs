import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

import { syncDirectory, writeFileIfChanged } from '../../../scripts/sync-files.mjs'
import { createManifest } from '../distribution/manifest.mjs'
import { DEV_LOGOS } from '../iconhub/dev.ts'
import { PROVIDERS } from '../iconhub/paths.ts'
import { prepareIconHubAssets } from './generate-iconhub.mjs'

const root = fileURLToPath(new URL('../../../', import.meta.url))
const providerImages = fileURLToPath(new URL('../providers/previews', import.meta.url))
const providerLicenses = fileURLToPath(new URL('../providers/licenses', import.meta.url))
const hosts = ['workspace', 'landing', 'community']
const clean = process.argv.includes('--clean')
const requested = process.argv.slice(2).filter((argument) => argument !== '--clean')
const targets = requested.length ? requested : hosts
const unsupported = targets.filter((app) => !hosts.includes(app))
if (unsupported.length) throw new Error(`Unsupported IconHub host: ${unsupported.join(', ')}`)

if (clean) {
  for (const host of targets) {
    const target = path.join(root, 'frontend', host, 'public/icons')
    if (!existsSync(target)) continue
    for (const directory of [...PROVIDERS, 'devicon', 'providers', 'licenses']) {
      rmSync(path.join(target, directory), { recursive: true, force: true })
    }
    for (const entry of readdirSync(target)) {
      if (entry === 'manifest.json' || /\.sprite(?:\.[a-f0-9]{64})?\.svg$/.test(entry)) {
        rmSync(path.join(target, entry))
      }
    }
  }
  process.exit(0)
}

const assets = prepareIconHubAssets()
const catalogs = Object.fromEntries(
  PROVIDERS.map((provider) => [
    provider,
    {
      icons: readdirSync(path.join(assets, 'optimized', provider))
        .filter((name) => name.endsWith('.svg'))
        .map((name) => name.slice(0, -4)),
      sprite: readFileSync(path.join(assets, 'sprites', provider + '.sprite.svg')),
    },
  ]),
)
catalogs.devicon = { icons: [...DEV_LOGOS] }
const { manifest, immutable } = createManifest(catalogs)
for (const app of targets) {
  const target = path.join(root, 'frontend', app, 'public/icons')
  mkdirSync(target, { recursive: true })
  for (const provider of PROVIDERS) {
    syncDirectory(path.join(assets, 'optimized', provider), path.join(target, provider))
  }

  const sprites = new Set(PROVIDERS.map((provider) => provider + '.sprite.svg'))
  for (const entry of readdirSync(target)) {
    if (entry.endsWith('.sprite.svg') && !sprites.has(entry)) rmSync(path.join(target, entry))
  }
  for (const sprite of sprites) {
    const source = path.join(assets, 'sprites', sprite)
    writeFileIfChanged(path.join(target, sprite), readFileSync(source))
  }
  for (const [url, bytes] of immutable) writeFileIfChanged(path.join(target, url.slice(1)), bytes)
  writeFileIfChanged(path.join(target, 'manifest.json'), manifest)
  syncDirectory(path.join(root, 'frontend/icons/providers/devicon'), path.join(target, 'devicon'))
  syncDirectory(providerImages, path.join(target, 'providers'))
  syncDirectory(providerLicenses, path.join(target, 'licenses'))
  console.log(`IconHub assets synced to ${app}`)
}
