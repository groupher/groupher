export type IconSize = 'xs' | 'sm' | 'md' | 'lg' | 'xl' | '2xl'
export type Collection = 'site' | 'logos' | 'hub' | 'compare' | 'audit'
export type GlyphType = 'site' | 'logo'
export type GlyphEntry = {
  name: string
  category: string
  glyphType: GlyphType
  description?: string
  keywords?: string[]
  pair?: string
  filled?: boolean
  variants?: string[]
  source?: string
  license?: string | null
  noticeUrl?: string
  resourcePath?: string
}
export type HubEntry = { provider: string; name: string; url: string; bytes: number }
export type HubProviderSource = {
  package: string
  version: string
  license: string
  noticeUrl: string
}
export type HubIndex = Record<string, [name: string, bytes: number][]>
export type ProviderGlyph = {
  name: string
  mapping?: string
  url?: string
  bytes?: number
  status: string
}
export type Provider = {
  name: string
  total: number
  covered: number
  license: string
  noticeUrl?: string
  package: string
  version: string
  entries: ProviderGlyph[]
}
export type Source = { file: string; line?: number; column?: number }
export type Reference = Source & {
  name?: string
  source: string
  use: string
  consumers?: string[]
  styleRisks?: string[]
  test?: boolean
  classification?: string
}
export type Asset = {
  file: string
  name: string
  classification: string
  dynamicConsumersPossible: boolean
  staticallyReferenced: boolean
}
export type Duplicate = { hash: string; files: string[] }
export type UsageReport = {
  snapshotId: string
  inputHash: string
  generatedAt: string
  references: Reference[]
  assets: Asset[]
  unresolved: (Source & { reason: string; detail: string })[]
  duplicates: { exact: Duplicate[]; visualCandidates: Duplicate[] }
}
export type CoverageReport = {
  snapshotId: string
  inputHash: string
  providers: Record<
    string,
    {
      entries: Array<
        ProviderGlyph & {
          componentBytes?: number
          componentGzipBytes?: number
          componentBrotliBytes?: number
        }
      >
    }
  >
}
type EncodedBytes = { bytes: number; gzipBytes: number; brotliBytes: number }
export type RouteUsage = {
  id: string
  host: string
  path: string
  staticGraph?: { js: EncodedBytes } | null
  browser?: {
    status: 'measured' | 'unmeasured' | 'invalid'
    first?: { resources: { js?: { bytes: EncodedBytes | null } }; browserTransferBytes?: number }
  }
  buildVerified?: boolean
  attribution?: { status: 'measured' | 'unresolved'; independentRequests: number }
}
export type Report<T> = { status: 'current'; value: T } | { status: 'stale' | 'missing' }
export type AuditData = {
  usage: Report<UsageReport>
  coverage: Report<CoverageReport>
  bundle: Report<{ snapshotId: string; routes: RouteUsage[] }>
}
