declare module 'virtual:gallery-sources/hub' {
  const hub: import('./spec').HubIndex
  export default hub
}
declare module 'virtual:gallery-sources/logos' {
  const logos: import('./spec').GlyphEntry[]
  export default logos
}
declare module 'virtual:gallery-sources/providers' {
  const providers: import('./spec').Provider[]
  export default providers
}

declare module 'virtual:gallery-sources/hubSources' {
  const hubSources: Record<string, import('./spec').HubProviderSource>
  export default hubSources
}
