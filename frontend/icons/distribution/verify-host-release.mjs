import { createHash } from 'node:crypto'
import { readFile } from 'node:fs/promises'

import { releaseInput } from './release-input.mjs'

const origin = 'https://icons.groupher.com'
const sprite = await readFile(new URL('../generated/svg/logos.sprite.svg', import.meta.url))
const hash = createHash('sha256').update(sprite).digest('hex')

async function check() {
  const ready = await fetch(origin + '/release-ready.json', { cache: 'no-cache' })
  if (!ready.ok || (await ready.json()).inputHash !== releaseInput('resources')) {
    throw new Error('The required Icons resource snapshot has not passed publication verification')
  }
  const response = await fetch(origin + '/manifest.json', { cache: 'no-cache' })
  if (!response.ok) throw new Error(`Icon manifest HTTP ${response.status}`)
  const value = await response.json()
  if (value.logos?.sprite !== `/logos.sprite.${hash}.svg`) {
    throw new Error('Published Logo Sprite differs from this host candidate')
  }
  const published = await fetch(origin + '/logos.sprite.svg', { cache: 'no-cache' })
  if (!published.ok || !Buffer.from(await published.arrayBuffer()).equals(sprite)) {
    throw new Error('The stable Logo Sprite has not been published')
  }
}

await check()
