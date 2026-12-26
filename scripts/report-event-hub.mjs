import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('../', import.meta.url))
const manifest = JSON.parse(
  readFileSync(join(root, 'docs/migrations/event-hub-inventory.json'), 'utf8'),
)

// 只报告明确入口。动态调用和领域调用链需人工复核。
const writes =
  /\b(?:Outbox\.send|Events\.record_change|CMS\.Events\.emit|Jobs\.(?:account_event|subscribe_community|search_index|interaction_dispatch|interaction_consume|outbox_new)|Indexer\.(?:enqueue_upsert|enqueue_delete|enqueue_metrics|register_permanent_deletion)|SearchArtiments\.(?:upsert|delete(?:_confirmed)?|update_metrics(?:_confirmed)?)|Communities\.subscribe_(?:many_)?ifnot|Publications\.enqueue_due_reconciliations)\s*\(/g

function code(source) {
  return source.replace(/"""[\s\S]*?"""/g, '').replace(/^\s*#.*$/gm, '')
}

/** 清单与源码 -> 静态路由和写入口核对 -> 差异报告。 */
export function report(inventory, sources) {
  const missing = []
  const unknown = []
  const duplicate = []
  const unowned = []
  const paths = new Set()
  const routes = new Map()
  const registry = sources['cms/outbox/worker_registry'] ?? ''
  for (const [, branch, worker] of registry.matchAll(
    /(\{(?:type|"[^"]+"), "GroupherServer\.Jobs\.(\w+)"\}[\s\S]*?)->\s*true/g,
  )) {
    for (const [, type] of branch.matchAll(/"([\w]+\.[\w]+)"/g)) {
      if (routes.has(type)) duplicate.push(type)
      routes.set(type, worker)
    }
  }

  for (const row of [...inventory.outbox, ...inventory.interaction, ...inventory.other]) {
    const path = [row.type, row.source, row.entry].join(':')
    if (paths.has(path)) duplicate.push(path)
    paths.add(path)
    const source = code(sources[row.source] ?? '')
    for (const entry of row.entry.split(',')) {
      if (!source.includes(entry)) missing.push(path + ':' + entry)
    }
    if (!row.receiver || !row.phase || !row.decision) unowned.push(path)
  }

  for (const row of inventory.outbox) {
    if (routes.get(row.type) !== row.worker) unknown.push(row.type + ':' + row.worker)
    const source = code(sources[row.source] ?? '')
    if (!source.includes('"' + row.type + '"')) missing.push(row.type + ':' + row.source)
  }
  for (const type of routes.keys()) {
    if (!inventory.outbox.some((row) => row.type === type)) missing.push(type)
  }

  for (const [file, source] of Object.entries(sources)) {
    const count = [...code(source).matchAll(writes)].length
    const expected = inventory.writes[file] ?? 0
    if (count > expected) unowned.push(file + ' +' + (count - expected))
    if (count < expected) missing.push(file + ' -' + (expected - count))
  }
  for (const file of Object.keys(inventory.writes)) {
    if (!sources[file]) missing.push(file)
  }
  return {
    version: inventory.version,
    routes: routes.size,
    paths: paths.size,
    missing,
    unknown,
    duplicate,
    unowned,
    gaps: inventory.gaps,
  }
}

if (import.meta.main) {
  const base = join(root, manifest.root)
  const sources = {}
  for (const file of readdirSync(base, { recursive: true })) {
    if (file.endsWith('.ex')) sources[file.slice(0, -3)] = readFileSync(join(base, file), 'utf8')
  }
  console.log(JSON.stringify(report(manifest, sources), null, 2))
}
