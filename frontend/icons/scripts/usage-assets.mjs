import { existsSync, readFileSync } from 'node:fs'
import path from 'node:path'

import { contentHash, stableHash } from './snapshot.mjs'
import { iconTarget } from './usage-resolve.mjs'

function attributes(text, attribute) {
  return [
    ...new Set(
      [...text.matchAll(new RegExp(`\\b${attribute}=['"]([^'"]+)['"]`, 'g'))].map(
        (match) => match[1],
      ),
    ),
  ].sort()
}

export function graphicalMetadata(text) {
  const attributesFound = Object.fromEntries(
    ['viewBox', 'fill', 'stroke', 'width', 'height'].map((key) => [key, attributes(text, key)]),
  )
  const colors = [...attributesFound.fill, ...attributesFound.stroke]
  return {
    ...attributesFound,
    colorMode:
      colors.length === 0
        ? 'inherited'
        : colors.every((color) => /^(?:currentColor|none)$/i.test(color))
          ? 'currentColor'
          : 'explicit-or-mixed',
    localReferences: /url\(\s*["']?#|href=['"]#/.test(text),
    gradient: /<(?:linear|radial)Gradient\b/.test(text),
    mask: /<mask\b|\bmask=/.test(text),
  }
}

export function inventoryAssets(root, files, references) {
  const used = new Set(
    references.flatMap(({ source, resolved }) => [source, resolved]).filter(Boolean),
  )
  const usedResources = new Set(
    references
      .filter(({ provider, name }) => provider && name)
      .map(({ provider, name }) => `${provider}/${name}`),
  )
  const assets = []
  const exact = new Map()
  const normalizedSvg = new Map()
  const manifestPath = path.join(root, 'frontend/icons/raw/providers.json')
  const provenanceManifest = existsSync(manifestPath)
    ? JSON.parse(readFileSync(manifestPath, 'utf8'))
    : {}
  const providerSources = new Map([
    ['phosphor', ['@phosphor-icons/core', 'MIT']],
    ['lucide', ['lucide-static', 'ISC']],
    ['heroicons', ['@heroicons/react', 'MIT']],
    ['fa', ['@fortawesome/free-regular-svg-icons', 'CC-BY-4.0']],
  ])
  function addDuplicate(index, key, file) {
    if (!index.has(key)) index.set(key, [])
    index.get(key).push(file)
  }

  for (const [file, hash] of files) {
    const source = iconTarget(file, file)
    const logoFile = /^frontend\/icons\/logos\/.+\.[jt]sx$/.test(file)
    const rawFile = source?.provider && file.includes('/raw/')
    const generatedSite = /^frontend\/icons\/site\/generated\/.+\.[jt]sx?$/.test(file)
    const asset =
      source?.legacy || source?.classification === 'artwork' || logoFile || rawFile || generatedSite
    if (
      !asset ||
      !/\.(?:[jt]sx?|svg)$/.test(file) ||
      /(?:\.test\.[jt]sx?$|\/index\.[jt]sx?$)/.test(file)
    )
      continue
    const text = readFileSync(path.join(root, file), 'utf8')
    if (!/<svg\b/.test(text)) continue
    const metadata = graphicalMetadata(text)
    const license = providerSources.get(source?.provider)
    const lobe = /\/logos\/ai\//.test(file)
    const record = provenanceManifest[source?.provider]
    const provenance = record
      ? {
          source: record.package,
          version: record.version,
          license: record.license,
          notice: `frontend/icons/raw/${record.notice}`,
        }
      : license
        ? { source: license[0], license: license[1] }
        : lobe
          ? { source: 'Lobe Icons', license: 'MIT', record: 'LobeIcons.LICENSE.txt' }
          : { source: 'repository', license: null, needsReview: true }
    const artwork = [
      ...text.matchAll(/<(?:path|circle|rect|polyline|polygon|line|ellipse)\b([^>]*?)(?:\/>|>)/g),
    ].map((match) => match[0].replace(/\s+/g, ' '))
    if (artwork.length) addDuplicate(normalizedSvg, stableHash([metadata.viewBox, artwork]), file)
    addDuplicate(exact, hash ?? contentHash(text), file)
    const staticallyReferenced =
      used.has(file) || (rawFile && usedResources.has(`${source.provider}/${source.name}`))
    assets.push({
      file,
      name: source?.name ?? path.basename(file).split('.')[0],
      classification: source?.classification ?? 'system',
      ...(source?.provider ? { provider: source.provider } : {}),
      contentHash: hash,
      provenance,
      ...metadata,
      staticallyReferenced,
      // User-selectable graphics may be persisted or selected even without a static callsite.
      dynamicConsumersPossible: Boolean(rawFile),
    })
  }
  const groups = (index) =>
    [...index].filter(([, files]) => files.length > 1).map(([hash, files]) => ({ hash, files }))
  return { assets, duplicates: { exact: groups(exact), visualCandidates: groups(normalizedSvg) } }
}
