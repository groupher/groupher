type CatalogEntry = {
  name: string
  license?: string | null
  licenseFile?: string
  public?: boolean
  inherited?: boolean
}

/** Maps a licensed catalog entry to the public asset URL used by the builder and Gallery. */
export function licensedAssetPath(category: 'logos' | 'artwork', entry: CatalogEntry) {
  if (!entry.license || !entry.licenseFile || entry.public === false || entry.inherited) return
  const name = entry.name
    .replace(/([A-Z]+)([A-Z][a-z])/g, '$1-$2')
    .replace(/([a-z0-9])([A-Z])/g, '$1-$2')
    .toLowerCase()
  return `/${category}/${name}.svg`
}
