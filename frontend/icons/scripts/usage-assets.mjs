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
  const manifestPath = path.join(root, 'frontend/icons/providers/catalog.json')
  const provenanceManifest = existsSync(manifestPath)
    ? JSON.parse(readFileSync(manifestPath, 'utf8'))
    : {}
  const authored = new Map()
  for (const category of ['logos', 'artwork', 'landing']) {
    const directory = `frontend/icons/${category}`
    const file = path.join(root, directory, 'catalog.json')
    if (!existsSync(file)) continue
    for (const entry of JSON.parse(readFileSync(file, 'utf8')).entries) {
      authored.set(`${directory}/${entry.path}`, { ...entry, directory })
    }
  }
  const usedAssets = new Set(
    references.map(({ classification, name }) => `${classification}/${name}`),
  )
  function addDuplicate(index, key, file) {
    if (!index.has(key)) index.set(key, [])
    index.get(key).push(file)
  }

  for (const [file, hash] of files) {
    const source = iconTarget(file, file)
    const logoFile = /^frontend\/icons\/logos\/.+\.(?:svg|[jt]sx)$/.test(file)
    const rawFile = source?.provider && file.includes('/providers/')
    const generatedSite = /^frontend\/icons\/generated\/react\/site\/.+\.[jt]sx?$/.test(file)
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
    const author = authored.get(file)
    const record = provenanceManifest[source?.provider]
    const provenance = record
      ? {
          source: record.package,
          version: record.version,
          license: record.license,
          notice: `frontend/icons/providers/${record.notice}`,
        }
      : {
          source: author?.source ?? 'repository',
          license: author?.license ?? null,
          ...(author?.version ? { version: author.version } : {}),
          ...(author?.licenseFile ? { notice: `${author.directory}/${author.licenseFile}` } : {}),
          ...(!author?.license ? { needsReview: true } : {}),
        }
    const artwork = [
      ...text.matchAll(/<(?:path|circle|rect|polyline|polygon|line|ellipse)\b([^>]*?)(?:\/>|>)/g),
    ].map((match) => match[0].replace(/\s+/g, ' '))
    if (artwork.length) addDuplicate(normalizedSvg, stableHash([metadata.viewBox, artwork]), file)
    addDuplicate(exact, hash ?? contentHash(text), file)
    const name = author?.name ?? source?.name ?? path.basename(file).split('.')[0]
    const staticallyReferenced =
      used.has(file) ||
      (author && usedAssets.has(`${source.classification}/${name}`)) ||
      (rawFile && usedResources.has(`${source.provider}/${source.name}`))
    assets.push({
      file,
      name,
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
