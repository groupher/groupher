import { copyFile, mkdir, mkdtemp, readFile, readdir, rename, rm, writeFile } from 'node:fs/promises'
import { basename, dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

import { PROVIDERS } from '../iconhub/paths.ts'
import { prepareIconHubAssets } from '../scripts/generate-iconhub.mjs'
import { inspectLogoSvg } from '../scripts/logo-svg.mjs'
import { createManifest } from './manifest.mjs'

const iconsRoot = fileURLToPath(new URL('../', import.meta.url))

async function writeAsset(root, resource, body) {
  const target = join(root, resource)
  await mkdir(dirname(target), { recursive: true })
  await writeFile(target, body, { flag: 'wx' })
}

async function copyDirectory(root, resource, source, extension) {
  const entries = (await readdir(source, { withFileTypes: true }))
    .filter((entry) => entry.isFile() && entry.name.endsWith(extension))
    .sort((a, b) => a.name.localeCompare(b.name, 'en'))
  await mkdir(join(root, resource), { recursive: true })
  for (const { name } of entries) {
    await copyFile(join(source, name), join(root, resource, name))
  }
  return entries.map(({ name }) => name.slice(0, -extension.length))
}

async function buildRelease(root) {
  const hub = prepareIconHubAssets()
  const catalogs = {}
  for (const provider of PROVIDERS) {
    const icons = await copyDirectory(root, provider, join(hub, 'optimized', provider), '.svg')
    const sprite = await readFile(join(hub, 'sprites', provider + '.sprite.svg'))
    catalogs[provider] = { icons, sprite }
    await writeAsset(root, provider + '.sprite.svg', sprite)
  }

  const deviconPath = join(iconsRoot, 'providers/devicon')
  const devicons = (await readdir(deviconPath)).filter((name) => name.endsWith('-original.svg')).sort()
  for (const file of devicons) {
    const source = join(deviconPath, file)
    const svg = await readFile(source, 'utf8')
    inspectLogoSvg(svg, source)
    await writeAsset(root, 'devicon/' + file, svg)
  }
  catalogs.devicon = { icons: devicons.map((name) => name.slice(0, -'-original.svg'.length)) }

  const site = join(iconsRoot, 'generated/svg/site')
  for (const file of (await readdir(site)).filter((name) => name.endsWith('.svg')).sort()) {
    await writeAsset(root, 'site/' + file.toLowerCase(), await readFile(join(site, file)))
  }

  const notices = new Map()
  for (const category of ['logos', 'artwork']) {
    const { entries } = JSON.parse(
      await readFile(join(iconsRoot, category, 'catalog.json'), 'utf8'),
    )
    for (const entry of entries) {
      if (entry.licenseFile) {
        const notice = basename(entry.licenseFile).replace(/[^a-z0-9-]+/gi, '-')
        notices.set(notice, join(iconsRoot, category, entry.licenseFile))
      }
      if (!entry.license || !entry.licenseFile || entry.public === false || entry.inherited) continue
      const svg = join(iconsRoot, 'generated/svg', category, entry.name + '.svg')
      const name = entry.name
        .replace(/([A-Z]+)([A-Z][a-z])/g, '$1-$2')
        .replace(/([a-z0-9])([A-Z])/g, '$1-$2')
        .toLowerCase()
      await writeAsset(root, category + '/' + name + '.svg', await readFile(svg))
    }
  }
  for (const [name, source] of notices) {
    await writeAsset(root, 'licenses/' + name + '.txt', await readFile(source))
  }
  await writeAsset(
    root,
    'licenses/Site.txt',
    await readFile(join(iconsRoot, 'generated/react/site/LICENSE.txt')),
  )

  const logoSprite = await readFile(join(iconsRoot, 'generated/svg/logos.sprite.svg'))
  await writeAsset(root, 'logos.sprite.svg', logoSprite)
  catalogs.logos = { icons: [], sprite: logoSprite }
  await copyDirectory(root, 'providers', join(iconsRoot, 'providers/previews'), '.png')
  await copyDirectory(root, 'licenses', join(iconsRoot, 'providers/licenses'), '.txt')

  const { manifest, immutable } = createManifest(catalogs)
  for (const [url, bytes] of immutable) await writeAsset(root, url.slice(1), bytes)
  await writeAsset(root, 'manifest.json', manifest)
}

if (process.argv.length !== 3) throw new Error('Usage: node build.mjs <new-output-directory>')
const destination = resolve(process.argv[2])
await mkdir(dirname(destination), { recursive: true })
const stage = await mkdtemp(join(dirname(destination), '.' + basename(destination) + '-'))
try {
  await buildRelease(stage)
  await rename(stage, destination)
} finally {
  await rm(stage, { recursive: true, force: true })
}
