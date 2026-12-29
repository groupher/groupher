import { createHash } from 'node:crypto'
import {
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  renameSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { createRequire } from 'node:module'
import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { parseArgs } from 'node:util'

import { optimize } from 'svgo'

import { PROVIDERS } from '../iconhub/paths.ts'
import { inspectLogoSvg } from './logo-svg.mjs'

const require = createRequire(import.meta.url)
const appRoot = fileURLToPath(new URL('../', import.meta.url))
const rawRoot = path.join(appRoot, 'providers')
const cacheRoot = path.join(appRoot, '.iconhub-cache')
const catalogFile = path.join(appRoot, 'iconhub/catalog.ts')

export function providerAssetDirectory(provider) {
  return provider === 'phosphor' ? 'phosphor/regular' : provider
}

function writeSvg(dir, file, svg) {
  writeFileSync(path.join(dir, file), svg.endsWith('\n') ? svg : svg + '\n', 'utf8')
}

function namesFor(root, provider) {
  const names = readdirSync(path.join(root, providerAssetDirectory(provider)))
    .filter((name) => name.endsWith('.svg'))
    .sort()
    .map((name) => name.slice(0, -4))
  const invalid = names.find((name) => !/^[0-9a-z][0-9a-z-]*$/.test(name))
  if (invalid) throw new Error(`Invalid ${provider} icon filename: ${invalid}.svg`)
  if (provider === 'fa') return names.sort((a, b) => a.localeCompare(b, 'en'))
  if (provider === 'heroicons') {
    // Heroicons' outline module uses component filenames. Retain that order in the public sprite.
    const component = (name) =>
      name.replace(/(?:^|-)([a-z])/g, (_, letter) => letter.toUpperCase()) + 'Icon'
    return names.sort((a, b) => (component(a) < component(b) ? -1 : 1))
  }
  return names
}

function sourceDirectory(packageName, source) {
  // Package exports can hide package.json. Walk upward from the resolved main
  // until the declared package name matches, rather than assuming a hoisted install.
  let dir = path.dirname(require.resolve(packageName))
  for (;;) {
    const manifest = path.join(dir, 'package.json')
    if (existsSync(manifest) && JSON.parse(readFileSync(manifest, 'utf8')).name === packageName) {
      return path.join(dir, source)
    }
    const parent = path.dirname(dir)
    if (parent === dir) throw new Error('Missing manifest for ' + packageName)
    dir = parent
  }
}

async function refreshRawSources() {
  const manifests = JSON.parse(readFileSync(path.join(rawRoot, 'catalog.json'), 'utf8'))
  const check = (provider) => {
    const info = manifests[provider]
    const dir = sourceDirectory(info.package, '')
    const pkg = JSON.parse(readFileSync(path.join(dir, 'package.json'), 'utf8'))
    if (info.version !== pkg.version) {
      throw new Error(
        provider +
          ': update the locked source and license record together (' +
          info.version +
          ' recorded, ' +
          pkg.version +
          ' installed)',
      )
    }
    return dir
  }
  const roots = Object.fromEntries(PROVIDERS.map((provider) => [provider, check(provider)]))
  const stage = mkdtempSync(path.join(rawRoot, '.refresh-'))
  try {
    for (const provider of PROVIDERS)
      mkdirSync(path.join(stage, providerAssetDirectory(provider)), { recursive: true })

    const fa = await import('@fortawesome/free-regular-svg-icons')
    const byName = new Map()
    for (const value of Object.values(fa)) {
      if (value && typeof value === 'object' && 'iconName' in value && 'icon' in value)
        byName.set(value.iconName, value.icon)
    }
    for (const [name, [width, height, , , source]] of byName) {
      const paths = (Array.isArray(source) ? source : [source]).map(
        (segment) => '  <path d="' + segment + '"/>',
      )
      const svg = [
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' + width + ' ' + height + '">',
        ...paths,
        '</svg>',
        '',
      ].join('\n')
      writeSvg(path.join(stage, 'fa'), name + '.svg', svg)
    }

    mkdirSync(path.join(stage, 'phosphor/fill'))
    for (const [provider, entry] of [
      ['lucide', 'icons'],
      ['phosphor', 'assets/regular'],
    ]) {
      const source = path.join(roots[provider], entry)
      for (const name of readdirSync(source).filter((file) => file.endsWith('.svg'))) {
        copyFileSync(
          path.join(source, name),
          path.join(stage, providerAssetDirectory(provider), name),
        )
      }
    }

    const fillSource = path.join(roots.phosphor, 'assets/fill')
    for (const name of readdirSync(fillSource).filter((file) => file.endsWith('.svg'))) {
      copyFileSync(path.join(fillSource, name), path.join(stage, 'phosphor/fill', name))
    }

    const [{ default: React }, { renderToStaticMarkup }] = await Promise.all([
      import('react'),
      import('react-dom/server'),
    ])
    const source = path.join(roots.heroicons, '24/outline')
    for (const file of readdirSync(source).filter(
      (file) => file.endsWith('.js') && file !== 'index.js',
    )) {
      const name = file
        .replace(/Icon\.js$/, '')
        .replace(/([a-z0-9])([A-Z])/g, '$1-$2')
        .replace(/([A-Z]+)([A-Z][a-z])/g, '$1-$2')
        .toLowerCase()
      const Component = require(path.join(source, file))
      writeSvg(
        path.join(stage, 'heroicons'),
        name + '.svg',
        renderToStaticMarkup(React.createElement(Component)),
      )
    }

    for (const provider of PROVIDERS) {
      const incoming = new Set(namesFor(stage, provider))
      const removed = namesFor(rawRoot, provider).filter((name) => !incoming.has(name))
      if (removed.length)
        throw new Error(provider + ' refresh would remove saved icon names: ' + removed.join(', '))
    }
    const directories = [...PROVIDERS.map(providerAssetDirectory), 'phosphor/fill']
    for (const directory of directories) {
      for (const file of readdirSync(path.join(stage, directory))) {
        const source = path.join(stage, directory, file)
        validateProviderSvg(readFileSync(source, 'utf8'), source)
      }
    }
    for (const directory of directories) {
      for (const file of readdirSync(path.join(stage, directory))) {
        const candidate = readFileSync(path.join(stage, directory, file))
        const target = path.join(rawRoot, directory, file)
        if (!existsSync(target) || !candidate.equals(readFileSync(target))) {
          writeFileSync(target, candidate)
        }
      }
    }
  } finally {
    rmSync(stage, { recursive: true, force: true })
  }
}

const optimizeSvg = (svg, filePath) => {
  const result = optimize(svg, {
    path: filePath,
    multipass: true,
    plugins: [
      {
        name: 'preset-default',
        params: {
          overrides: {
            cleanupIds: false,
          },
        },
      },
      'removeDimensions',
    ],
  })

  return result.data
}

const parseAttributes = (tag) => {
  const attributes = {}
  const pattern = /([:\w-]+)\s*=\s*(['"])(.*?)\2/g
  let match = pattern.exec(tag)

  while (match) {
    attributes[match[1]] = match[3]
    match = pattern.exec(tag)
  }

  return attributes
}

const extractSvgParts = (svg) => {
  const normalized = svg
    .replace(/<\?xml[\s\S]*?\?>/g, '')
    .replace(/<!doctype[\s\S]*?>/gi, '')
    .trim()
  const openTagMatch = normalized.match(/<svg\b[^>]*>/i)

  if (!openTagMatch) {
    throw new Error('Invalid SVG: missing <svg> tag')
  }

  const attrs = parseAttributes(openTagMatch[0])
  const viewBox = attrs.viewBox || attrs.viewbox
  const inner = normalized
    .replace(/<svg\b[^>]*>/i, '')
    .replace(/<\/svg>\s*$/i, '')
    .trim()

  if (!viewBox) {
    throw new Error('Invalid SVG: missing viewBox')
  }

  return { attrs, inner, viewBox }
}

const symbolAttrsFromSvg = (attrs) => {
  const inheritedAttrs = [
    'fill',
    'stroke',
    'stroke-width',
    'stroke-linecap',
    'stroke-linejoin',
    'stroke-miterlimit',
    'fill-rule',
    'clip-rule',
  ]
  const parts = []

  for (const attr of inheritedAttrs) {
    if (attrs[attr]) parts.push(`${attr}="${attrs[attr]}"`)
  }

  if (!attrs.fill && !attrs.stroke) {
    parts.push('fill="currentColor"')
  }

  return parts.join(' ')
}

export function validateProviderSvg(svg, file) {
  if (inspectLogoSvg(svg, file).needsInstanceIds) {
    throw new Error(`${file}: shared provider sprites cannot contain local IDs`)
  }
}

function optimizeProvider(provider, inputs, root) {
  const optimizedDir = path.join(root, 'optimized', provider)
  mkdirSync(optimizedDir, { recursive: true })
  const symbols = []

  for (const { name, file, data } of inputs) {
    const source = data.toString('utf8')
    validateProviderSvg(source, file)
    const optimizedSvg = optimizeSvg(source, path.join(rawRoot, file))
    const { attrs, inner, viewBox } = extractSvgParts(optimizedSvg)

    writeSvg(optimizedDir, path.basename(file), optimizedSvg)

    const symbolAttrs = symbolAttrsFromSvg(attrs)
    const attrsPart = symbolAttrs ? ` ${symbolAttrs}` : ''
    symbols.push(
      `  <symbol id="${provider}-${name}" viewBox="${viewBox}"${attrsPart}>${inner}</symbol>`,
    )
  }

  const sprite = ['<svg xmlns="http://www.w3.org/2000/svg">', ...symbols, '</svg>', ''].join('\n')

  writeSvg(path.join(root, 'sprites'), `${provider}.sprite.svg`, sprite)
}

function catalogContents(names) {
  const entries = PROVIDERS.map((provider) => {
    const values = names[provider].map((name) => "    '" + name + "',").join('\n')
    return '  ' + provider + ': [\n' + values + '\n  ],'
  }).join('\n')
  return [
    '// 由 frontend/icons/scripts/generate-iconhub.mjs 生成。',
    '// 更新素材后使用 pnpm generate:icons。',
    "import { PROVIDERS } from './paths'",
    '',
    "export const PICKER_PROVIDERS = ['all', ...PROVIDERS] as const",
    '',
    'export const ICONS = {',
    entries,
    '} as const',
    '',
    'export type TPickerProvider = (typeof PICKER_PROVIDERS)[number]',
    'export type TIconName = (typeof ICONS)[keyof typeof ICONS][number]',
    '',
  ].join('\n')
}

function catalogInputs() {
  return Object.fromEntries(PROVIDERS.map((provider) => [provider, namesFor(rawRoot, provider)]))
}

function writeCatalog({ check = false } = {}) {
  const expected = catalogContents(catalogInputs())
  if (existsSync(catalogFile) && readFileSync(catalogFile, 'utf8') === expected) return
  if (check) throw new Error('IconHub catalog has drifted, run pnpm generate:icons')
  writeFileSync(catalogFile, expected, 'utf8')
}

/** Build an immutable cache; two concurrent app builds can share the same result. */
export function prepareIconHubAssets() {
  writeCatalog({ check: true })
  const names = catalogInputs()
  const digest = createHash('sha256')
    .update(readFileSync(fileURLToPath(import.meta.url)))
    .update(readFileSync(new URL('./logo-svg.mjs', import.meta.url)))
    .update(readFileSync(path.join(sourceDirectory('svgo', ''), 'package.json')))
  const inputs = Object.fromEntries(
    PROVIDERS.map((provider) => [
      provider,
      names[provider].map((name) => {
        const file = providerAssetDirectory(provider) + '/' + name + '.svg'
        const data = readFileSync(path.join(rawRoot, file))
        digest.update(file).update('\0').update(String(data.length)).update('\0').update(data)
        return { name, file, data }
      }),
    ]),
  )
  const destination = path.join(cacheRoot, digest.digest('hex'))
  if (existsSync(destination)) return destination

  mkdirSync(cacheRoot, { recursive: true })
  const stage = mkdtempSync(path.join(cacheRoot, '.build-'))
  try {
    mkdirSync(path.join(stage, 'sprites'))
    for (const provider of PROVIDERS) optimizeProvider(provider, inputs[provider], stage)
    try {
      renameSync(stage, destination)
    } catch (error) {
      if (!['EEXIST', 'ENOTEMPTY'].includes(error.code) || !existsSync(destination)) throw error
    }
  } finally {
    rmSync(stage, { recursive: true, force: true })
  }
  return destination
}

async function main() {
  const { values } = parseArgs({
    options: { refresh: { type: 'boolean' }, check: { type: 'boolean' } },
  })
  if (values.refresh && values.check) throw new Error('Choose --refresh or --check')
  if (values.refresh) await refreshRawSources()
  writeCatalog({ check: values.check })
  if (!values.check) console.log('IconHub assets ready at ' + prepareIconHubAssets())
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) await main()
