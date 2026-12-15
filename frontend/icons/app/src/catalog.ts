import * as Logo from '@groupher/icons/logos'
import * as Icon from '@groupher/icons/site'

export { default as logos } from 'virtual:gallery-sources/logos'
import siteCatalog from '../../site/catalog.json'
import siteConfig from '../../site/config.json'
import type { GlyphEntry, IconSize } from './spec'

export const selectedProvider = siteConfig.provider
export const siteCategories = siteCatalog.categories
export const logoCategories = siteCatalog.logoCategories
export const site = siteCatalog.entries.map((entry): GlyphEntry => ({
  ...entry,
  glyphType: 'site',
}))
export const systemGlyphs = Icon
export const brandGlyphs = Logo
export const sizes: Record<IconSize, number> = { xs: 12, sm: 14, md: 16, lg: 20, xl: 24, '2xl': 32 }

const providerMappings = Object.values(siteCatalog.providers) as Record<string, string>[]

export function matchingGlyph(entry: GlyphEntry, query: string) {
  const tokens = query.trim().toLowerCase().split(/\s+/)
  const words = [
    entry.name,
    entry.category,
    entry.description,
    entry.pair,
    ...(entry.keywords ?? []),
    ...(entry.variants ?? []),
    ...(entry.glyphType === 'site' ? providerMappings.map((provider) => provider[entry.name]) : []),
  ]
    .join(' ')
    .toLowerCase()
  return tokens.every((token) => words.includes(token))
}

export function jsxFor(entry: GlyphEntry, size: IconSize) {
  const namespace = entry.glyphType === 'site' ? 'Icon' : 'Logo'
  const source = entry.glyphType === 'site' ? 'site' : 'logos'
  const props = entry.glyphType === 'site' && size !== 'md' ? ` size="${size}"` : ''
  return `import * as ${namespace} from '@groupher/icons/${source}'\n\n<${namespace}.${entry.name}${props} />`
}
