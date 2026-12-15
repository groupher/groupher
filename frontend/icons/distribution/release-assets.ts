const isPersistedResource = (path: string) =>
  /^\/(?:phosphor|lucide|heroicons|fa|devicon)\/[a-z0-9-]+\.svg$/.test(path) ||
  /^\/licenses\/(?:Phosphor|Lucide|Heroicons|FontAwesome|Devicon)\.txt$/.test(path)

export function keepPersistedResources<Asset>(resources: Record<string, Asset>) {
  return Object.fromEntries(Object.entries(resources).filter(([path]) => isPersistedResource(path)))
}

export function restoreVerifiedResources<Asset>(
  verified: Record<string, Asset>,
  provisional: Record<string, Asset>,
) {
  return { ...keepPersistedResources(provisional), ...verified }
}

export function isVerifiedRelease(
  release: { verified?: boolean; expiresAt?: number },
  uploadedAt?: number,
) {
  return (
    release.verified === true &&
    (release.expiresAt === undefined ||
      (uploadedAt !== undefined && uploadedAt < release.expiresAt))
  )
}
