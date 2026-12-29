import { createHash } from 'node:crypto'
import { readFile, writeFile } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { brotliCompressSync, gzipSync } from 'node:zlib'

import { JSDOM } from 'jsdom'
import { format } from 'oxfmt'

import { buildNativeAssets } from './generate-native.mjs'

export const packageRoot = fileURLToPath(new URL('../', import.meta.url))
const root = resolve(packageRoot, '../..')
const svgNamespace = 'http://www.w3.org/2000/svg'
const parser = new new JSDOM().window.DOMParser()
const tags = new Set(['circle', 'ellipse', 'g', 'line', 'path', 'polygon', 'polyline', 'rect'])
const geometry = new Set([
  'cx',
  'cy',
  'd',
  'height',
  'points',
  'r',
  'rx',
  'ry',
  'width',
  'x',
  'x1',
  'x2',
  'y',
  'y1',
  'y2',
])
const appearance = new Set([
  'fill',
  'fill-opacity',
  'fill-rule',
  'clip-rule',
  'opacity',
  'stroke',
  'stroke-width',
  'stroke-opacity',
  'stroke-linecap',
  'stroke-linejoin',
  'stroke-miterlimit',
  'stroke-dasharray',
  'stroke-dashoffset',
  'transform',
])
const providers = ['phosphor', 'lucide']

export function digest(value) {
  return createHash('sha256').update(value).digest('hex')
}

function jsxName(name) {
  return name.replace(/-([a-z])/g, (_, letter) => letter.toUpperCase())
}

function validateValue(name, value, label) {
  if (
    /url\s*\(|[<>&]|[\u0000-\u001f]/i.test(value) ||
    (['fill', 'stroke'].includes(name) && !/^(?:none|currentColor)$/.test(value))
  ) {
    throw new Error(`${label}: unsafe or non-themeable SVG attribute ${name}`)
  }
}

function svgChildren(node, label) {
  return Array.from(node.childNodes).flatMap((child) => {
    if (child.nodeType === 8 || (child.nodeType === 3 && !child.textContent.trim())) return []
    if (child.nodeType !== 1 || child.namespaceURI !== svgNamespace || !tags.has(child.localName)) {
      throw new Error(`${label}: unsupported SVG child ${child.nodeName}`)
    }
    const attrs = Array.from(child.attributes, ({ name, value }) => {
      if (!geometry.has(name) && !appearance.has(name)) {
        throw new Error(`${label}: unsupported SVG attribute ${name}`)
      }
      validateValue(name, value, label)
      return ` ${jsxName(name)}={${JSON.stringify(value)}}`
    }).join('')
    const nested = svgChildren(child, label).join('')
    return [
      nested
        ? `<${child.localName}${attrs}>${nested}</${child.localName}>`
        : `<${child.localName}${attrs} />`,
    ]
  })
}

export function compileSvg(xml, label) {
  if (/<!DOCTYPE|<!ENTITY|<\?/i.test(xml))
    throw new Error(`${label}: SVG directives are unsupported`)
  const node = parser.parseFromString(xml, 'image/svg+xml').documentElement
  if (node.localName !== 'svg' || node.namespaceURI !== svgNamespace) {
    throw new Error(`${label}: expected a valid SVG root`)
  }
  const viewBox = node.getAttribute('viewBox')
  if (!viewBox || viewBox.trim().split(/\s+/).length !== 4 || !/^[0-9.\s-]+$/.test(viewBox)) {
    throw new Error(`${label}: expected a numeric viewBox`)
  }

  const attributes = { fill: 'currentColor' }
  for (const { name, value } of node.attributes) {
    if (['xmlns', 'viewBox', 'width', 'height', 'class'].includes(name)) continue
    if (!appearance.has(name)) throw new Error(`${label}: unsupported root attribute ${name}`)
    validateValue(name, value, label)
    attributes[jsxName(name)] = value
  }
  const children = svgChildren(node, label).join('')
  if (!children) throw new Error(`${label}: no SVG geometry`)
  const key = JSON.stringify([viewBox, attributes, children])
  const path = /^<path d=\{("(?:[^"\\]|\\.)*")\} \/>$/.exec(children)
  const usePathGlyph =
    path &&
    viewBox === '0 0 256 256' &&
    attributes.fill === 'currentColor' &&
    Object.keys(attributes).length === 1
  const source = usePathGlyph
    ? `import { createPathGlyph } from '../../../../site/glyph'

export default /* @__PURE__ */ createPathGlyph(${path[1]})
`
    : `import { createGlyph } from '../../../../site/glyph'

export default /* @__PURE__ */ createGlyph(${JSON.stringify(viewBox)}, ${JSON.stringify(attributes)}, <>${children}</>)
`
  const clean = node.cloneNode(true)
  for (const name of ['width', 'height', 'class']) clean.removeAttribute(name)
  if (!clean.hasAttribute('fill')) clean.setAttribute('fill', 'currentColor')
  clean.setAttribute('aria-hidden', 'true')
  return { key, source, svg: clean.outerHTML + '\n' }
}

function validateCatalog(catalog, selected) {
  if (!providers.includes(selected)) throw new Error(`Unknown site provider: ${selected}`)
  const entries = new Map()
  for (const entry of catalog.entries) {
    if (!/^[A-Z][A-Za-z0-9]*$/.test(entry.name) || entries.has(entry.name)) {
      throw new Error(`Invalid or duplicate icon name: ${entry.name}`)
    }
    if (
      !catalog.categories.includes(entry.category) ||
      typeof entry.description !== 'string' ||
      !entry.description.trim() ||
      !Array.isArray(entry.keywords) ||
      entry.keywords.some((keyword) => typeof keyword !== 'string' || !keyword.trim())
    ) {
      throw new Error(`Incomplete icon metadata: ${entry.name}`)
    }
    entries.set(entry.name, entry)
  }
  for (const entry of entries.values()) {
    if (
      (entry.filled && !entry.pair) ||
      (entry.pair && (entry.pair === entry.name || entries.get(entry.pair)?.pair !== entry.name))
    ) {
      throw new Error(`Invalid state pair: ${entry.name}`)
    }
  }
  for (const [provider, mappings] of Object.entries(catalog.providers)) {
    if (!providers.includes(provider)) throw new Error(`Unknown mapping provider: ${provider}`)
    for (const [name, source] of Object.entries(mappings)) {
      if (!entries.has(name) || !/^[a-z0-9]+(?:-[a-z0-9]+)*(?::fill)?$/.test(source)) {
        throw new Error(`Invalid provider mapping: ${provider}/${name}`)
      }
      if (source.endsWith(':fill') && (provider !== 'phosphor' || !entries.get(name).filled)) {
        throw new Error(`Fill requires an explicitly paired state: ${provider}/${name}`)
      }
    }
  }
  return [...entries.values()].sort((left, right) => left.name.localeCompare(right.name, 'en'))
}

async function providerSource(name, catalog) {
  const metadata = catalog[name]
  const licenseText = await readFile(join(packageRoot, 'providers', metadata.notice), 'utf8')
  return { ...metadata, licenseText, licenseHash: digest(licenseText) }
}

async function readGlyph(name, mapping) {
  const [asset, weight] = mapping.split(':')
  const path =
    name === 'phosphor'
      ? join(name, weight ?? 'regular', `${asset}${weight ? '-fill' : ''}.svg`)
      : join(name, `${asset}.svg`)
  try {
    const xml = await readFile(join(packageRoot, 'providers', path), 'utf8')
    return { ...compileSvg(xml, path), path, hash: digest(xml), bytes: Buffer.byteLength(xml) }
  } catch (error) {
    if (error.code === 'ENOENT') return { path, missing: true }
    throw error
  }
}

async function formatGenerated(generated) {
  const options = JSON.parse(await readFile(join(packageRoot, 'oxfmt.json'), 'utf8'))
  const result = await Promise.all(
    [...generated].map(async ([path, code]) => {
      if (path.endsWith('.svg')) return [path, code]
      const output = await format(path, code, options)
      if (output.errors.length)
        throw new Error(`Failed to format generated icon ${path}: ${JSON.stringify(output.errors)}`)
      return [path, output.code]
    }),
  )
  return new Map(result)
}

export async function buildSite(catalog, selected) {
  const entries = validateCatalog(catalog, selected)
  const providerCatalog = JSON.parse(
    await readFile(join(packageRoot, 'providers/catalog.json'), 'utf8'),
  )
  const generated = new Map()
  const coverage = {}
  let selectedLicense

  for (const provider of providers) {
    const source = await providerSource(provider, providerCatalog)
    if (provider === selected) selectedLicense = source.licenseText
    const cache = new Map()
    const shapes = new Map()
    const rows = []
    for (const { name } of entries) {
      const mapping = catalog.providers[provider]?.[name]
      if (mapping && !cache.has(mapping)) {
        cache.set(mapping, await readGlyph(provider, mapping))
      }
      const glyph = cache.get(mapping)
      if (!glyph || glyph.missing) {
        rows.push({ name, mapping, path: glyph?.path, status: 'missing' })
        continue
      }

      const shape = shapes.get(glyph.key) ?? `glyph-${digest(glyph.key).slice(0, 16)}`
      const geometryFile = `react/site/geometry/${shape}.tsx`
      shapes.set(glyph.key, shape)
      if (provider === selected) {
        generated.set(geometryFile, glyph.source)
        generated.set(
          `react/site/semantics/${name}.ts`,
          `export { default } from '../geometry/${shape}'\n`,
        )
        generated.set(`svg/site/${name}.svg`, glyph.svg)
      }
      rows.push({
        name,
        mapping,
        path: glyph.path,
        hash: glyph.hash,
        shape,
        bytes: glyph.bytes,
        componentBytes: Buffer.byteLength(glyph.source),
        componentGzipBytes: gzipSync(glyph.source).byteLength,
        componentBrotliBytes: brotliCompressSync(glyph.source).byteLength,
        status: 'covered',
      })
    }
    coverage[provider] = {
      package: source.package,
      version: source.version,
      license: source.license,
      licenseHash: source.licenseHash,
      total: entries.length,
      covered: rows.filter((row) => row.status === 'covered').length,
      geometryCount: shapes.size,
      entries: rows,
    }
  }

  const missing = coverage[selected].entries.filter(({ status }) => status === 'missing')
  if (missing.length === 0) {
    generated.set(
      'react/site/provider.ts',
      `export const activeProvider: ${providers.map(JSON.stringify).join(' | ')} = ${JSON.stringify(selected)}\n`,
    )
    generated.set(
      'react/site/index.ts',
      entries
        .map(({ name }) => `export { default as ${name} } from './semantics/${name}'\n`)
        .join(''),
    )
    generated.set(
      'types/index.ts',
      `export type { TIconProps, TIconSize } from '../../site/glyph'
export type { TLogoName } from './logos'
export type TIconName = ${entries.map(({ name }) => JSON.stringify(name)).join(' | ') || 'never'}
`,
    )
  }
  if (!missing.length) {
    for (const [path, content] of await buildNativeAssets(catalog.logoCategories)) {
      generated.set(path, content)
    }
  }
  const formatted = await formatGenerated(generated)
  if (!missing.length) formatted.set('react/site/LICENSE.txt', selectedLicense)
  return { generated: formatted, coverage, missing }
}

export async function readInputs(directory = packageRoot) {
  const catalog = await readFile(join(directory, 'site/catalog.json'), 'utf8')
  const config = await readFile(join(directory, 'site/config.json'), 'utf8')
  return {
    catalog: JSON.parse(catalog),
    config: JSON.parse(config),
    version: digest(JSON.stringify([catalog, config])),
  }
}

export async function coverageMetadata(selected, coverage, snapshot) {
  const { captureSnapshot, reportMetadata } = await import('./snapshot.mjs')
  const inputPaths = (path) =>
    path === 'pnpm-lock.yaml' ||
    path === 'frontend/icons/oxfmt.json' ||
    /^frontend\/icons\/(?:site\/|providers\/|scripts\/(?:generate-site|snapshot))/.test(path)
  return reportMetadata(snapshot ?? captureSnapshot(root), {
    toolVersion: '1.0.0',
    inputPaths,
    extraInputs: { selected, coverage },
  })
}

async function main() {
  const { catalog, config, version } = await readInputs()
  const selected = config.provider
  const { generated, coverage, missing } = await buildSite(catalog, selected)
  if (missing.length === 0) {
    const { publishGenerated } = await import('./transaction.mjs')
    await publishGenerated({ generated, version, check: process.argv.includes('--check') })
  }

  const report = process.argv.find((argument) => argument.startsWith('--report='))?.slice(9)
  if (report) {
    const metadata = await coverageMetadata(selected, coverage)
    await writeFile(
      resolve(report),
      JSON.stringify({ ...metadata, selected, providers: coverage }, null, 2) + '\n',
    )
  }
  if (missing.length) {
    throw new Error(
      `Missing ${selected} mappings: ${missing.map(({ name, path }) => `${name} (${path ?? 'unmapped'})`).join(', ')}`,
    )
  }
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) {
  main().catch((error) => {
    console.error(error.message)
    process.exitCode = 1
  })
}
