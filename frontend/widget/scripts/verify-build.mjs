import { access, readFile } from 'node:fs/promises'
import { resolve } from 'node:path'
import { gzipSync } from 'node:zlib'

const widgetRoot = resolve(import.meta.dirname, '..')
const distPath = resolve(widgetRoot, 'dist')
const loaderPath = resolve(distPath, 'v1.js')
const manifestPath = resolve(distPath, '.vite/manifest.json')

await Promise.all([
  access(resolve(distPath, 'demo/index.html')),
  access(resolve(distPath, 'icons/licenses/Site.txt')),
])
const [loader, manifestSource] = await Promise.all([
  readFile(loaderPath, 'utf8'),
  readFile(manifestPath, 'utf8'),
])
const manifest = JSON.parse(manifestSource)
const runtime = manifest['src/main.ts']
const loaderEntry = manifest['src/loader/index.ts']

if (loader.includes('import.meta')) {
  throw new Error('The stable Widget loader must remain compatible with classic scripts.')
}
if (loader.includes('widget-runtime.00000000.js')) {
  throw new Error('The stable Widget loader contains an unresolved runtime asset placeholder.')
}
if (loaderEntry?.file !== 'v1.js' || !runtime?.file?.startsWith('assets/widget-runtime.')) {
  throw new Error('The Widget manifest does not contain the expected loader and runtime entries.')
}

console.log(`Verified classic loader ${loaderEntry.file} -> ${runtime.file}`)

// Count each network resource once, including styles if they become separate assets.
const collectFiles = (entry, files) => {
  if (files.has(entry.file)) return
  files.add(entry.file)
  for (const css of entry.css ?? []) files.add(css)
  for (const dependency of entry.imports ?? []) collectFiles(manifest[dependency], files)
}

const compressedBytes = async (files) => {
  let bytes = 0
  for (const file of files) {
    bytes += gzipSync(await readFile(resolve(distPath, file)), { level: 9 }).length
  }
  return bytes
}

const beforeClick = new Set()
collectFiles(loaderEntry, beforeClick)
const afterClick = new Set()
collectFiles(runtime, afterClick)
for (const name of beforeClick) afterClick.delete(name)
const loaderBytes = await compressedBytes(beforeClick)
const runtimeBytes = await compressedBytes(afterClick)
console.log(`Widget transfer (gzip -9): loader ${loaderBytes} B, first click ${runtimeBytes} B`)
if (loaderBytes > 3 * 1024 || runtimeBytes > 22 * 1024) {
  throw new Error('Widget transfer exceeds the 3 KiB loader or 22 KiB first-click budget.')
}

const loaded = new Set([...beforeClick, ...afterClick])
for (const [label, key, limit] of [
  ['first annotation', 'src/annotations/controller.ts', 18 * 1024],
  ['first screenshot', 'src/annotations/rasterize.ts', 2 * 1024],
]) {
  const resources = new Set()
  collectFiles(manifest[key], resources)
  for (const name of loaded) resources.delete(name)
  if (!resources.size) throw new Error(`${label} must load on demand`)
  const bytes = await compressedBytes(resources)
  console.log(`Widget ${label}: ${bytes} gzip B, ${resources.size} additional requests`)
  if (bytes > limit) throw new Error(`${label} exceeds its ${limit} B gzip budget`)
  for (const name of resources) loaded.add(name)
}
