import { PROVIDERS, type TIconProvider } from './paths'

type ProviderCatalog = { icons: string[]; sprite: string }
export type IconHubManifest = Record<TIconProvider, ProviderCatalog> & {
  devicon: { icons: string[] }
}

const iconName = /^[a-z0-9][a-z0-9-]*$/
const object = (value: unknown): Record<string, unknown> => {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) {
    throw new TypeError('Invalid IconHub manifest entry')
  }
  return value as Record<string, unknown>
}

function names(value: unknown): string[] {
  if (
    !Array.isArray(value) ||
    !value.every((name) => typeof name === 'string' && iconName.test(name)) ||
    new Set(value).size !== value.length
  ) {
    throw new TypeError('Invalid IconHub manifest names')
  }
  return value
}

export function parseIconHubManifest(value: unknown): IconHubManifest {
  const manifest = object(value)
  const providers = Object.fromEntries(
    PROVIDERS.map((provider) => {
      const { icons, sprite } = object(manifest[provider])
      if (
        typeof sprite !== 'string' ||
        !new RegExp(`^/${provider}\\.sprite\\.[a-f0-9]{64}\\.svg$`).test(sprite)
      ) {
        throw new TypeError(`Invalid IconHub sprite for ${provider}`)
      }
      return [provider, { icons: names(icons), sprite }]
    }),
  ) as Record<TIconProvider, ProviderCatalog>
  return { ...providers, devicon: { icons: names(object(manifest.devicon).icons) } }
}

let request: Promise<IconHubManifest> | undefined

/** Starts the same-origin catalog request only when the picker needs it. */
export function loadIconHubManifest(): Promise<IconHubManifest> {
  if (!request) {
    request = fetch('/icons/manifest.json', { cache: 'no-cache' })
      .then(async (response) => {
        if (!response.ok) throw new Error(`IconHub manifest HTTP ${response.status}`)
        return parseIconHubManifest(await response.json())
      })
      .finally(() => {
        request = undefined
      })
  }
  return request
}
