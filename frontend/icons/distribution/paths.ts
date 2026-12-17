const assetSegment = '[A-Za-z0-9][A-Za-z0-9-]*'
const spriteLibraries = 'logos|phosphor|lucide|heroicons|fa|devicon'
const svgDirectory = 'site|logos|artwork|phosphor|lucide|heroicons|fa|devicon'

const publicPaths = [
  /^\/(?:manifest|release-ready)\.json$/,
  new RegExp(`^/(?:${spriteLibraries})\\.sprite(?:\\.[a-f0-9]{64})?\\.svg$`),
  new RegExp(`^/(?:${svgDirectory})/(?:${assetSegment}/)*${assetSegment}\\.svg$`),
  new RegExp(`^/licenses/${assetSegment}\\.txt$`),
  /^\/providers\/(?:phosphor|lucide|heroicons|fa|devicon)\.png$/,
]

/** Maps an allowlisted application URL to the asset service's public pathname. */
export function iconResourcePath(pathname: string): string | undefined {
  if (!pathname.startsWith('/icons/')) return undefined
  const resource = pathname.slice('/icons'.length)
  return publicPaths.some((pattern) => pattern.test(resource)) ? resource : undefined
}
