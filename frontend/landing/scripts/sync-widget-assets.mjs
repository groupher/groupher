import { copyFile, mkdir, readFile } from 'node:fs/promises'
import path from 'node:path'

const dist = path.resolve(import.meta.dirname, '../../widget/dist')
const target = path.resolve(import.meta.dirname, '../public/widget')
const manifest = JSON.parse(await readFile(path.join(dist, '.vite/manifest.json'), 'utf8'))
const visited = new Set()

async function copyEntry(key) {
  if (visited.has(key)) return
  visited.add(key)
  const entry = manifest[key]
  for (const dependency of [...(entry.imports ?? []), ...(entry.dynamicImports ?? [])]) {
    await copyEntry(dependency)
  }
  for (const file of [entry.file, ...(entry.css ?? []), ...(entry.assets ?? [])]) {
    const dest = path.join(target, file)
    await mkdir(path.dirname(dest), { recursive: true })
    await copyFile(path.join(dist, file), dest)
  }
}

await copyEntry('src/main.ts')
await copyEntry('src/loader/index.ts')
