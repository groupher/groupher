import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { brotliCompressSync, constants, gzipSync } from 'node:zlib'

export const targets = JSON.parse(readFileSync(new URL('./targets.json', import.meta.url), 'utf8'))

const read = (dir, name) => JSON.parse(readFileSync(join(dir, name + '.json'), 'utf8'))
const compress = { gzip: 9, brotli: 11 }

function production(graph, target) {
  const { mode, plugins, cloudflareEnvironment, nodeEnvironment } = graph.config
  if (
    mode !== 'production' ||
    graph.config.app !== target.app ||
    (cloudflareEnvironment !== 'production' &&
      (target.app !== 'landing' || cloudflareEnvironment)) ||
    nodeEnvironment !== 'production' ||
    graph.e2eAuthStack ||
    !plugins.includes('vite-plugin-cloudflare')
  ) {
    throw new Error('Bundle 必须来自启用 Cloudflare 插件的生产构建')
  }
}

function measureFile(dir, file) {
  const content = readFileSync(join(dir, file))
  return {
    file,
    sha256: createHash('sha256').update(content).digest('hex'),
    rawKb: content.byteLength / 1000,
    gzipKb: gzipSync(content, { level: compress.gzip }).byteLength / 1000,
    brotliKb:
      brotliCompressSync(content, {
        params: { [constants.BROTLI_PARAM_QUALITY]: compress.brotli },
      }).byteLength / 1000,
  }
}

function closure(graph, routeModules, linkedAssets = []) {
  const byFile = new Map(graph.chunks.map((chunk) => [chunk.file, chunk]))
  const entries = graph.chunks.filter(({ entry }) => entry).map(({ file }) => file)
  if (!entries.length) throw new Error('Bundle 缺少入口')
  const files = new Set()
  const chunks = new Map()
  const external = new Set()
  const visit = (file, path) => {
    if (files.has(file)) return
    const chunk = byFile.get(file)
    if (!chunk) {
      external.add(file)
      return
    }
    files.add(file)
    chunks.set(file, { chunk, path })
    for (const css of chunk.css) files.add(css)
    for (const dependency of chunk.imports) visit(dependency, [...path, dependency])
  }
  for (const entry of entries) visit(entry, [entry])
  for (const file of linkedAssets) {
    if (file.endsWith('.css')) files.add(file)
    else visit(file, [file])
  }
  for (const source of routeModules) {
    const starts = graph.chunks.filter(({ modules }) =>
      modules.some(({ id }) => id === source || id.startsWith(source + '?tsr-split')),
    )
    if (!starts.length) throw new Error(`构建缺少路由模块 ${source}`)
    for (const { file } of starts) visit(file, [source, file])
  }
  const dynamic = new Set([...chunks.values()].flatMap(({ chunk }) => chunk.dynamic))
  for (const file of files) dynamic.delete(file)
  return {
    files: [...files].sort().map((file) => measureFile(graph.dir, file)),
    external: [...external].sort(),
    asyncCandidates: [...dynamic].sort(),
    chunks: [...chunks.values()],
  }
}

const logical = (id) => id.replace(/^.*?node_modules\/\.pnpm\/[^/]+\/node_modules\//, 'npm:')

function initialModulePaths(initial, routes) {
  const modules = new Map(
    initial.chunks.flatMap(({ chunk }) => chunk.modules.map((module) => [module.id, module])),
  )
  const paths = new Map()
  const queue = Array.from(modules, ([id]) => id)
    .filter((id) => routes.some((source) => id === source || id.startsWith(source + '?tsr-split')))
    .map((id) => [id])
  for (let index = 0; index < queue.length; index++) {
    const path = queue[index]
    const id = path.at(-1)
    if (paths.has(id)) continue
    paths.set(id, path.map(logical))
    for (const dependency of modules.get(id).imports) {
      if (modules.has(dependency) && !paths.has(dependency)) queue.push([...path, dependency])
    }
  }
  return paths
}

function prerenderedPage(graph, file) {
  const source = readFileSync(join(graph.dir, file), 'utf8')
  const base = graph.config.base
  const available = new Set(graph.files)
  const assets = [
    ...new Set(
      [...source.matchAll(/\b(?:src|href)="([^"?#]+)(?:[?#][^"]*)?"/g)]
        .map(([, href]) => href)
        .filter((href) => href.startsWith(base) && /\.(js|css)$/.test(href))
        .map((href) => href.slice(base.length)),
    ),
  ]
  if (
    !assets.some((asset) => asset.endsWith('.js')) ||
    assets.some((asset) => !available.has(asset))
  ) {
    throw new Error(`预渲染页面缺少可核验的生产资源 ${file}`)
  }
  return { size: measureFile(graph.dir, file), assets }
}

/** 从核验过的生产构建图测量指定路由的客户端与 SSR 静态闭包。 */
export function measureBundle(key, graphDir) {
  const target = targets[key]
  if (!target) throw new Error(`未知 Bundle target ${key}`)
  const client = read(graphDir, 'client')
  production(client, target)
  const server = target.html ? null : read(graphDir, 'ssr')
  if (server) production(server, target)
  const html = target.html ? prerenderedPage(client, target.html) : null
  const initial = closure(client, target.modules, html?.assets)
  const serverInitial = server ? closure(server, target.modules) : null
  const scopes = { client: initial, ...(serverInitial ? { server: serverInitial } : {}) }
  const metrics = {}
  for (const [scope, { files }] of Object.entries(scopes)) {
    for (const ext of ['js', 'css']) {
      const relevant = files.filter(({ file }) => file.endsWith('.' + ext))
      for (const unit of ['raw', 'gzip', 'brotli']) {
        const total = relevant.reduce((sum, file) => sum + file[unit + 'Kb'], 0)
        metrics[`${scope}-${ext}-${unit}-kb`] = Number(total.toFixed(3))
      }
    }
  }
  if (html) {
    for (const unit of ['raw', 'gzip', 'brotli']) {
      metrics[`client-html-${unit}-kb`] = Number(html.size[unit + 'Kb'].toFixed(3))
    }
  }

  const dependencies = {}
  const paths = initialModulePaths(initial, target.modules)
  for (const [name, source] of Object.entries(target.dependencyGroups)) {
    const pattern = new RegExp(source)
    const matches = new Map()
    for (const { chunk, path } of initial.chunks) {
      for (const { id } of chunk.modules) {
        const module = logical(id)
        if (pattern.test(module)) matches.set(module, paths.get(id) ?? [...path, module])
      }
    }
    metrics[`initial-${name}-modules`] = matches.size
    dependencies[name] = [...matches.values()]
  }

  const modules = [
    ...new Set(initial.chunks.flatMap(({ chunk }) => chunk.modules.map(({ id }) => logical(id)))),
  ].sort()
  return {
    key,
    status: 'collected',
    dimensions: {
      route: target.route,
      locale: target.locale,
      phase: target.phase,
      identity: target.identity,
    },
    comparison: {
      client: client.config,
      ...(server ? { server: server.config } : { html: target.html }),
      compress,
      codec: {
        runtime: process.versions.bun ? 'bun' : 'node',
        version: process.versions.bun ?? process.versions.node,
        zlib: process.versions.zlib,
      },
      routeModules: target.modules,
    },
    metrics,
    dependencies,
    modules,
    assets: {
      client: initial.files,
      ...(serverInitial ? { server: serverInitial.files } : { html: html.size }),
    },
    inventory: Object.fromEntries(
      Object.entries(scopes).map(([scope, measured]) => [
        scope,
        {
          outputFiles: (scope === 'client' ? client : server).files,
          asyncCandidates: measured.asyncCandidates,
          external: measured.external,
        },
      ]),
    ),
  }
}

if (import.meta.main) {
  if (!process.versions.bun) throw new Error('生产 Bundle 压缩使用锁定的 Bun 工具链')
  console.log(JSON.stringify(measureBundle(process.argv[2], process.argv[3]), null, 2))
}
