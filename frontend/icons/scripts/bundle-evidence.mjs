import { createHash } from 'node:crypto'
import { readFile, readdir, stat } from 'node:fs/promises'
import path from 'node:path'
import { promisify } from 'node:util'
import { brotliCompress, constants, gzip } from 'node:zlib'

const gzipBytes = promisify(gzip)
const brotliBytes = promisify(brotliCompress)
const localAssetUrl = 'https://artifact.invalid'

export const compression = {
  gzip: { level: 9 },
  brotli: { quality: 11, mode: 'text' },
}

export const sha256 = (content) => createHash('sha256').update(content).digest('hex')
export const readJson = async (filename) => JSON.parse(await readFile(filename, 'utf8'))
export const zeroSizes = { bytes: 0, gzipBytes: 0, brotliBytes: 0 }

export async function bytesByEncoding(input) {
  const [gzipped, brotlied] = await Promise.all([
    gzipBytes(input, compression.gzip),
    brotliBytes(input, {
      params: {
        [constants.BROTLI_PARAM_QUALITY]: compression.brotli.quality,
        [constants.BROTLI_PARAM_MODE]: constants.BROTLI_MODE_TEXT,
      },
    }),
  ])
  return {
    bytes: input.byteLength,
    gzipBytes: gzipped.byteLength,
    brotliBytes: brotlied.byteLength,
  }
}

export function sumSizes(items) {
  return Object.fromEntries(
    Object.keys(zeroSizes).map((key) => [key, items.reduce((total, item) => total + item[key], 0)]),
  )
}

async function filesUnder(directory) {
  const entries = await readdir(directory, { recursive: true, withFileTypes: true })
  return entries
    .filter((entry) => entry.isFile())
    .map((entry) => path.join(entry.parentPath, entry.name))
    .sort()
}

export async function findHostArtifacts(base, host) {
  const workdir = path.join(base, host)
  if (host === 'widget') return { client: workdir, server: null }
  const workers = (await filesUnder(workdir)).filter(
    (file) => path.basename(file) === 'worker.config.json',
  )
  const matches = []
  for (const file of workers) {
    const config = await readJson(file)
    const assetsDirectory = await stat(path.join(path.dirname(file), 'assets')).catch((error) => {
      if (error.code !== 'ENOENT') throw error
      return null
    })
    if (config.name === host && assetsDirectory?.isDirectory()) {
      matches.push(path.dirname(file))
    }
  }
  if (matches.length !== 1) {
    throw new Error(
      `Expected one compiled Worker asset directory for ${host}; found ${matches.length}`,
    )
  }

  const runtime =
    host === 'landing'
      ? workers.find((file) => path.basename(path.dirname(file)) === 'prerender')
      : path.join(matches[0], 'worker.config.json')
  return {
    client: path.join(matches[0], 'assets'),
    server: runtime ? path.join(path.dirname(runtime), 'bundle') : null,
  }
}

export async function collectArtifacts(roots) {
  const totals = {}
  for (const [scope, directory] of Object.entries(roots)) {
    if (!directory) continue
    const totalsByExtension = {}
    const files = await filesUnder(directory)
    for (const file of files) {
      const ext = path.extname(file) || '(none)'
      const bucket = (totalsByExtension[ext] ??= { count: 0, bytes: 0 })
      bucket.count += 1
      bucket.bytes += (await stat(file)).size
    }
    totals[scope] = {
      count: files.length,
      bytes: Object.values(totalsByExtension).reduce((sum, file) => sum + file.bytes, 0),
      byExtension: totalsByExtension,
    }
  }
  return totals
}

export async function readStartManifest(server) {
  const candidates = (await filesUnder(server)).filter((file) =>
    /^_tanstack-start-manifest_v-.+\.js$/.test(path.basename(file)),
  )
  if (candidates.length !== 1) {
    throw new Error(`Expected one TanStack Start route manifest; found ${candidates.length}`)
  }

  // TanStack emits the manifest as a dependency-free ESM export in the server bundle.
  const module = await readFile(candidates[0])
  const { tsrStartManifest } = await import(
    `data:text/javascript;base64,${module.toString('base64')}`
  )
  return tsrStartManifest().routes
}

export function getAssetFile(url, host) {
  const { pathname } = new URL(url, localAssetUrl)
  const file = decodeURIComponent(pathname).replace(/^\//, '')
  return host === 'landing' ? file.replace(/^landing\/assets\//, 'assets/') : file
}

export function normalizeBuildAssetNames(files) {
  const byName = new Map()
  const byIdentity = new Map()
  for (const { file, facade } of files) {
    const name = path.posix.basename(file)
    const match = /^(.+)-[\w-]{8}(\.(?:[cm]?js|css))$/.exec(name)
    if (!match) continue
    const identity = `${match[1]}-${facade ? sha256(facade) : ''}${match[2]}`
    byName.set(name, byName.has(name) ? null : identity)
    byIdentity.set(identity, byIdentity.has(identity) ? null : name)
  }
  const names = new Map([...byName].filter(([name, identity]) => byIdentity.get(identity) === name))

  return (source) =>
    source.replace(
      /(?<=["'`/])[\w.@-]+\.(?:[cm]?js|css)(?=["'`?#]|$)/g,
      (name) => names.get(name) ?? name,
    )
}

export async function firstViewScriptIdentity(trace, host, getAsset) {
  const responses = [
    ...new Map(
      trace.filter((entry) => entry.phase === 'first').map((entry) => [entry.url, entry]),
    ).values(),
  ].filter((entry) => entry.resource === 'js' && entry.status >= 200 && entry.status < 300)
  if (!responses.length) return null

  const assets = await Promise.all(
    responses.map(async ({ url, sha256: responseHash }) => {
      const asset = await getAsset(getAssetFile(url, host))
      return asset && asset.sha256 === responseHash ? asset.identity : null
    }),
  )
  return assets.every(Boolean) ? sha256(JSON.stringify(assets.sort())) : null
}

export function getStaticRouteFiles(routeManifest, clientIndex, routeId, host) {
  if (!routeManifest[routeId]) {
    throw new Error(`Route ${routeId} is absent from ${host}'s build manifest`)
  }
  const matchedRoutes = Object.keys(routeManifest).filter(
    (id) =>
      id === routeId || id === '__root__' || (!id.endsWith('/') && routeId.startsWith(id + '/')),
  )
  const preloads = new Set()
  for (const id of matchedRoutes) {
    const route = routeManifest[id]
    for (const item of [...(route.preloads ?? []), ...(route.css ?? [])]) {
      preloads.add(getAssetFile(typeof item === 'string' ? item : item.href, host))
    }
  }

  const chunks = new Map(clientIndex.files.map((chunk) => [chunk.file, chunk]))
  for (const file of preloads) {
    const chunk = chunks.get(file)
    for (const dependency of chunk?.imports ?? []) {
      if (chunks.has(dependency)) preloads.add(dependency)
    }
  }
  return [...preloads].sort()
}
