import { readFile } from 'node:fs/promises'
import path from 'node:path'

import { iconResourcePath } from '../distribution/paths.ts'
import { sha256 } from './bundle-evidence.mjs'

const mediaTypes = {
  '.svg': 'image/svg+xml',
  '.json': 'application/json',
  '.png': 'image/png',
  '.txt': 'text/plain',
}

export async function replayIconDistribution(directory, inventory, pathname) {
  const resource = iconResourcePath('/icons' + pathname)
  if (!directory || !resource) return undefined
  const expected = inventory[resource]
  if (!expected) return new Response('Frozen Icons resource not found', { status: 404 })
  const body = await readFile(path.join(directory, resource))
  if (sha256(body) !== expected) throw new Error(`Frozen Icons resource changed: ${resource}`)
  return new Response(body, { headers: { 'content-type': mediaTypes[path.extname(resource)] } })
}
