export type TGitHubSource = {
  platform: 'github'
  repo: string
  branch: string
  contentRoot: string
}

export type TImportSource =
  | TGitHubSource
  | { platform: 'archive'; sourceKey: string; artifactRef: string }

export type TSourceCollection = {
  sourceCollectionKey: string
  title: string
  slug: string
}

export type TImportTarget = {
  sourceCollectionKeys: string[]
  targetKey: string
  existingCollectionId?: string | null
  newCollectionSpec?: { name: string; slug: string; requestKey: string } | null
}

export const DECISIONS = [
  'keepLocal',
  'useSource',
  'skip',
  'independentCopy',
  'share',
  'confirmMapping',
  'confirmMappingKeepLocal',
  'confirmMappingUseSource',
] as const

export type TNavigationDecision = {
  targetKey: string
  sourceCollectionKey: string
  nodeKey: string
  contentKey?: never
  action: 'keepLocal' | 'useSource'
}

export type TImportDecision =
  | TNavigationDecision
  | {
      targetKey: string
      contentKey: string
      action: (typeof DECISIONS)[number]
    }

export type TReview = Pick<TImportJob, 'jobId' | 'planRevision' | 'expiresAt'>

export type TComparison = Record<
  'body' | 'navigation' | 'assets',
  {
    base: string | null
    source: string | null
    local: string | null
  }
>

export type TImportOperation = {
  comparison?: TComparison
  retained?: { contentDecision: string | null; navigationDecision: string | null }
  nodeType?: string
  parentKey?: string | null
  index?: number
  mappingConfirmation?: boolean
  shared?: boolean
  orderNormalized?: boolean
  pinSkipped?: boolean
  targetKey: string
  sourceCollectionKey: string
  nodeKey: string
  contentKey: string | null
  operation: string
  decision: string | null
  contentDecision: string | null
  navigationDecision: string | null
}

export type TImportUnit = {
  unitId: string
  dependencies?: {
    fromTargetKey: string
    toTargetKey: string
    dependencyType: 'link' | 'content'
    key: string
  }[]
  targetKeys: string[]
}

export type TImportPlan = {
  units: TImportUnit[]
  operations: TImportOperation[]
  warnings?: {
    reason?: string
    code: string
    path?: string
    targetKey?: string
    sourceCollectionKey?: string
    nodeKey?: string
  }[]
  conflicts: {
    dimension?: 'content' | 'navigation'
    targetKey: string | null
    contentKey: string | null
    code: string
    path?: string
    sourceCollectionKey?: string
    nodeKey?: string
    unitId?: string
    reference?: { sourceCollectionKey?: string; nodeKey?: string; contentKey?: string }
    resolution?: 'skip' | 'fixSource'
  }[]
  decisions: TImportDecision[]
}

export type TUnitCounts = {
  total: number
  pending: number
  ready: number
  failed: number
  skipped: number
}

export type TImportJob = {
  sourceCollections: TSourceCollection[]
  plan: TImportPlan | null
  jobId: string
  status: string
  planRevision: number
  expiresAt: string
  progress: { units?: Record<string, TUnitCounts>; bodies?: TUnitCounts }
  targets: TImportTarget[]
  errorCode?: string | null
  retryable: boolean
  retryGeneration?: string | null
  actions: string[]
}
