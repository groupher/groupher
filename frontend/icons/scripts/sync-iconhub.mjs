import { readFileSync, readdirSync, rmSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

import { syncDirectory, writeFileIfChanged } from '../../../scripts/sync-files.mjs'
import { PROVIDERS } from '../iconhub/paths.ts'
import { prepareIconHubAssets } from './generate-iconhub.mjs'

const root = fileURLToPath(new URL('../../../', import.meta.url))
const providerImages = fileURLToPath(new URL('../raw/providers', import.meta.url))
const providerLicenses = fileURLToPath(new URL('../raw/licenses', import.meta.url))
const hosts = ['dash', 'landing', 'community']
const requested = process.argv.slice(2)
const targets = requested.length ? requested : hosts
const unsupported = targets.filter((app) => !hosts.includes(app))
if (unsupported.length) throw new Error(`Unsupported IconHub host: ${unsupported.join(', ')}`)

const assets = prepareIconHubAssets()
for (const app of targets) {
  const target = path.join(root, 'frontend', app, 'public/icons')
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
  syncDirectory(providerImages, path.join(target, 'providers'))
  syncDirectory(providerLicenses, path.join(target, 'licenses'))
  console.log(`IconHub assets synced to ${app}`)
}
