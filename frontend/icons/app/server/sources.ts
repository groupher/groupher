import { readFile, readdir, stat } from 'node:fs/promises'
import path from 'node:path'

import { licensedAssetPath } from '../../distribution/catalog-paths.ts'
import { providerAssetDirectory } from '../../scripts/generate-iconhub.mjs'
import { buildSite, digest, readInputs } from '../../scripts/generate-site.mjs'
import { hubPreviewUrl } from '../src/hub-preview.ts'
import type { GlyphEntry, HubIndex, HubProviderSource, Provider } from '../src/spec'

type CoveredGlyph = {
  name: string
  status: string
  mapping?: string
  path?: string
  hash?: string
  bytes?: number
}
type ProviderCoverage = Omit<Provider, 'entries' | 'name'> & { entries: CoveredGlyph[] }

export async function readSources(root: string) {
  const { catalog, config } = await readInputs()
  const { coverage: rawCoverage } = await buildSite(catalog, config.provider)
  const coverage = rawCoverage as Record<string, ProviderCoverage>
  const assets = new Map<string, string>()
  const logoDirectory = path.join(root, 'frontend/icons/logos')
  const rawDirectory = path.join(root, 'frontend/icons/providers')
  const logoData = JSON.parse(await readFile(path.join(logoDirectory, 'catalog.json'), 'utf8')) as {
    entries: (Omit<GlyphEntry, 'glyphType'> & {
      licenseFile?: string
      inherited?: boolean
      public?: boolean
    })[]
  }
  const logos = logoData.entries.map((entry) => {
    const { name, category, description, source, license, variants, keywords, licenseFile } = entry
    const noticeUrl =
      licenseFile && /^[a-z]+\/[A-Za-z0-9.]+\.txt$/.test(licenseFile)
        ? `/gallery-assets/notices/logos/${path.basename(licenseFile)}`
        : undefined
    if (noticeUrl && licenseFile) assets.set(noticeUrl, path.join(logoDirectory, licenseFile))
    return {
      name,
      category,
      description,
      source,
      license,
      variants,
      keywords,
      noticeUrl,
      resourcePath: licensedAssetPath('logos', entry),
      glyphType: 'logo' as const,
    }
  })
  const rawProviders = JSON.parse(
    await readFile(path.join(rawDirectory, 'catalog.json'), 'utf8'),
  ) as Record<string, Omit<HubProviderSource, 'noticeUrl'> & { notice: string }>
  const hubSources = Object.fromEntries(
    Object.entries(rawProviders).map(([provider, { notice, ...metadata }]) => {
      if (!/^[a-z]+$/.test(provider) || !/^licenses\/[A-Za-z0-9.]+\.txt$/.test(notice)) {
        throw new Error(`Invalid IconHub notice for ${provider}`)
      }
      const noticeUrl = `/gallery-assets/notices/hub/${provider}.txt`
      assets.set(noticeUrl, path.join(rawDirectory, notice))
      return [provider, { ...metadata, noticeUrl }]
    }),
  )
  const providers: Provider[] = []
  for (const [name, provider] of Object.entries(coverage)) {
    const entries = await Promise.all(
      provider.entries.map(async (entry) => {
        if (entry.status !== 'covered' || !entry.path || !entry.hash) {
          return { name: entry.name, mapping: entry.mapping, status: entry.status }
        }
        const source = path.join(rawDirectory, entry.path)
        const url = `/gallery-assets/compare/${name}/${entry.hash}.svg`
        if (digest(await readFile(source)) !== entry.hash)
          throw new Error(`Provider asset changed while reading ${entry.path}`)
        assets.set(url, source)
        return {
          name: entry.name,
          mapping: entry.mapping,
          status: entry.status,
          bytes: entry.bytes,
          url,
        }
      }),
    )
    providers.push({
      name,
      package: provider.package,
      version: provider.version,
      license: provider.license,
      noticeUrl: hubSources[name]?.noticeUrl,
      total: provider.total,
      covered: provider.covered,
      entries,
    })
  }

  const hub: HubIndex = {}
  for (const provider of Object.keys(hubSources)) {
    const directoryPath = path.join(rawDirectory, providerAssetDirectory(provider))
    const files = (await readdir(directoryPath, { withFileTypes: true })).filter(
      (file) => file.isFile() && /^[a-z0-9][a-z0-9-]*\.svg$/.test(file.name),
    )
    hub[provider] = await Promise.all(
      files
        .sort((a, b) => a.name.localeCompare(b.name))
        .map(async (file) => {
          const name = file.name.slice(0, -4)
          const source = path.join(directoryPath, file.name)
          assets.set(hubPreviewUrl(provider, name), source)
          return [name, (await stat(source)).size]
        }),
    )
  }
  return { assets, hub, hubSources, providers, logos, coverage, selected: config.provider }
}
