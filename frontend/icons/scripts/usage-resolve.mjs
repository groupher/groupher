import { readFileSync } from 'node:fs'
import path from 'node:path'

import { nativeSiteSvg } from './react-icons.mjs'

const posix = path.posix
const sourceExtensions = [
  '.tsx',
  '.ts',
  '.jsx',
  '.js',
  '.mts',
  '.mjs',
  '.cts',
  '.cjs',
  '.css',
  '.json',
  '.svg',
]

export function moduleResolver(root, files) {
  const aliases = JSON.parse(readFileSync(path.join(root, 'frontend/tsconfig.paths.json'), 'utf8'))
    .compilerOptions.paths
  const packages = new Map()
  for (const file of files.keys()) {
    if (!/^(?:frontend|packages|contracts)\/.+\/package\.json$/.test(file)) continue
    const pkg = JSON.parse(readFileSync(path.join(root, file), 'utf8'))
    if (pkg.name) packages.set(pkg.name, { dir: posix.dirname(file), pkg })
  }
  function exists(filename) {
    const target = filename.replace(/\.(?:js|jsx|mjs|cjs)$/, '')
    return [
      filename,
      ...sourceExtensions.map((ext) => target + ext),
      ...sourceExtensions.map((ext) => `${filename}/index${ext}`),
    ].find((candidate) => files.has(candidate))
  }
  return (file, specifier) => {
    const name = specifier.replace(/[?#].*$/, '')
    if (name.startsWith('.')) return exists(posix.join(posix.dirname(file), name))
    for (const [alias, targets] of Object.entries(aliases)) {
      const prefix = alias.endsWith('*') ? alias.slice(0, -1) : alias
      const matches = alias.endsWith('*') ? name.startsWith(prefix) : name === alias
      if (!matches) continue
      for (const pattern of targets) {
        const resolved = exists(
          posix.join('frontend', pattern.replace('*', name.slice(prefix.length))),
        )
        if (resolved) return resolved
      }
    }
    if (name.startsWith('~/')) return exists(posix.join('frontend/core', name.slice(2)))
    if (name.startsWith('/')) return exists(`frontend/${file.split('/')[1]}/public${name}`)

    const parts = name.split('/')
    const length = name.startsWith('@') ? 2 : 1
    const data = packages.get(parts.slice(0, length).join('/'))
    if (!data) return undefined
    const subpath = parts.slice(length).join('/')
    const entry = subpath ? `./${subpath}` : '.'
    const exports = data.pkg.exports
    let exported = typeof exports === 'string' && entry === '.' ? exports : exports?.[entry]
    if (exported === undefined && typeof exports === 'object' && exports !== null) {
      for (const [pattern, value] of Object.entries(exports)) {
        if (pattern.endsWith('*') && entry.startsWith(pattern.slice(0, -1))) {
          exported =
            typeof value === 'string' ? value.replace('*', entry.slice(pattern.length - 1)) : value
        }
      }
    }
    if (exported && typeof exported === 'object')
      exported = exported.import ?? exported.default ?? exported.types
    return exists(
      posix.join(data.dir, exported ?? (subpath || data.pkg.module || data.pkg.main || 'index')),
    )
  }
}

const coreIcons = /^frontend\/core\/icons\//
const rawIcon =
  /^(?:frontend\/(?:core\/assets\/icons\/raw|icons\/providers)\/([^/]+)\/|frontend\/[^/]+\/public\/icons\/([^/]+)\/)/
const external =
  /^(?:@phosphor-icons\/|@heroicons\/|@fortawesome\/|lucide-(?:react|static)(?:\/|$))/
const hubPath = /^frontend\/core\/ui\/IconHub\/index\./
const inPackage = /^(?:@groupher\/icons\/|frontend\/icons\/)/
const providerValues = new Set(['lucide', 'phosphor', 'heroicons', 'fa'])

export function iconTarget(specifier, resolved, member = 'default') {
  const filename = resolved ?? specifier.replace(/^~\/icons\//, 'frontend/core/icons/')
  const raw = filename.match(rawIcon)
  if (raw && /\.svg$/.test(filename)) {
    return {
      classification: 'selectable',
      source: filename,
      provider: raw[1] ?? raw[2],
      name: posix.basename(filename, '.svg'),
    }
  }
  if (hubPath.test(filename) || specifier === '~/ui/IconHub') {
    return { classification: 'selectable', source: filename, name: 'IconHub', hub: true }
  }
  if (coreIcons.test(filename)) {
    const logo = /^frontend\/core\/icons\/logos\//.test(filename)
    return {
      classification: logo ? 'brand' : /\/nation\//.test(filename) ? 'review' : 'system',
      source: filename,
      name: posix.basename(filename).replace(/\.[^.]+$/, ''),
      legacy: true,
    }
  }
  const artwork = specifier.match(/^@groupher\/icons\/(?:artwork|landing)\/(.+)$/)
  if (artwork || /^frontend\/icons\/(?:artwork|landing)\//.test(filename)) {
    const source = resolved ?? filename
    return {
      classification: 'artwork',
      source,
      name: posix.basename(artwork?.[1] ?? source).replace(/\.[^.]+$/, ''),
    }
  }
  const svg = specifier.match(nativeSiteSvg)
  if (svg) {
    return {
      classification: 'system',
      source: specifier,
      ...(resolved ? { resolved } : {}),
      name: svg[1],
    }
  }
  const entry = specifier.match(/^@groupher\/icons\/(site|logos)(?:\/([^/]+))?$/)
  if (entry) {
    return {
      classification: entry[1] === 'site' ? 'system' : 'brand',
      source: specifier,
      ...(resolved ? { resolved } : {}),
      name: entry[2] ?? member,
      ...(member === '*' && !entry[2] ? { namespace: true } : {}),
    }
  }
  if (inPackage.test(filename) && /\/logos\//.test(filename) && !/\/index\./.test(filename)) {
    return {
      classification: 'brand',
      source: filename,
      name: posix.basename(filename).replace(/\.[^.]+$/, ''),
    }
  }
  if (external.test(specifier)) {
    return { classification: 'review', source: specifier, name: member, external: true }
  }
  return undefined
}

export function iconResource(value) {
  if (typeof value !== 'string') return undefined
  const file = value.match(/\/icons\/([a-z]+)\/([a-zA-Z0-9_-]+)\.svg(?:[?#].*)?$/)
  const sprite = value.match(/\/icons\/([a-z]+)\.sprite\.svg(?:#([a-zA-Z0-9_-]+))?$/)
  if (file && providerValues.has(file[1])) {
    return { classification: 'review', source: value, provider: file[1], name: file[2] }
  }
  if (sprite && providerValues.has(sprite[1])) {
    return {
      classification: 'review',
      source: value,
      provider: sprite[1],
      name: sprite[2]?.replace(`${sprite[1]}-`, ''),
    }
  }
  return undefined
}
