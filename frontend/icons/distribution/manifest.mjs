import { createHash } from 'node:crypto'

const hash = (content) => createHash('sha256').update(content).digest('hex')
const providerName = /^[a-z][a-z0-9-]*$/
const iconName = /^[a-z0-9][a-z0-9-]*$/

/** Produces the manifest and immutable URLs from the exact bytes to be published. */
export function createManifest(catalogs) {
  const manifest = {}
  const immutable = new Map()
  for (const [provider, { icons, sprite }] of Object.entries(catalogs).sort(([a], [b]) =>
    a.localeCompare(b, 'en'),
  )) {
    if (!providerName.test(provider)) throw new Error(`Invalid provider: ${provider}`)
    if (new Set(icons).size !== icons.length || icons.some((name) => !iconName.test(name))) {
      throw new Error(`Invalid or duplicate icon name in ${provider}`)
    }
    const entry = { icons: [...icons].sort() }
    if (sprite) {
      entry.sprite = `/${provider}.sprite.${hash(sprite)}.svg`
      immutable.set(entry.sprite, sprite)
    }
    manifest[provider] = entry
  }
  return { manifest: JSON.stringify(manifest) + '\n', immutable }
}
