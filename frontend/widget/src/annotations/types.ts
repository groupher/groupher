/** Local, first-stage annotation contract. Persisted verbatim in IndexedDB. */

export type AnnotationKind = 'point' | 'element' | 'region' | 'text'

export const annotationLabels: Record<AnnotationKind, string> = {
  point: '位置',
  region: '区域',
  element: '元素',
  text: '文字',
}

export type PageContext = {
  title?: string
  url?: string
  pageKey?: string
  businessObjectKey?: string
  stateKey?: string
}

export type ViewportRect = {
  left: number
  top: number
  width: number
  height: number
}

export type NormalizedRect = {
  x: number
  y: number
  width: number
  height: number
}

export type AnnotationAuthor = {
  id: string
  name: string
  initials: string
  color: string
}

export type RegionAnchor = {
  selector: string
  rect: ViewportRect
}

export type RegionGeometry = {
  containerSelector: string
  containerViewport: ViewportRect
  inner: NormalizedRect
  innerViewport: ViewportRect
  outer: NormalizedRect
  outerViewport: ViewportRect
  anchors: {
    left?: RegionAnchor
    right?: RegionAnchor
    top?: RegionAnchor
    bottom?: RegionAnchor
    gap?: number
    baseWidth?: number
    baseHeight?: number
  }
}

export type Screenshot = {
  status: 'pending' | 'ok' | 'partial' | 'failed' | 'removed'
  dataUrl?: string
  width?: number
  height?: number
  crop?: NormalizedRect
  inner?: NormalizedRect
  missing?: number
  error?: string
}

export type AnnotationIdentity = {
  scope?: 'page' | 'object'
  hostObjectKey?: string
  hostStateKey?: string
  origin: string
  pathname?: string
  pageKey: string
  businessObjectKey?: string
  stateKey?: string
  title?: string
  url?: string
}

export type AnnotationText = {
  quote: string
  prefix: string
  suffix: string
  startPath: number[]
  endPath: number[]
  startOffset: number
  endOffset: number
  rects: ViewportRect[]
}

export type AnchorBoundary = { selector: string; boundary: 'frame' | 'shadow'; pathname?: string }

export type Annotation = {
  id: string
  visibility?: 'inherit' | 'admins_only'
  schemaVersion: 1
  speechUrl?: string
  imageRef?: string
  draftId: string
  author: AnnotationAuthor
  kind: AnnotationKind
  note: string
  createdAt: string
  identity: AnnotationIdentity
  target: {
    name: string
    boundaries?: AnchorBoundary[]
    text?: string
    selector: string
    relativeSelector?: string
    attributes?: Record<string, string>
  }
  viewport: ViewportRect
  scroll: { x: number; y: number }
  devicePixelRatio: number
  point?: { x: number; y: number }
  element?: {
    relativeSelector: string
    rect: ViewportRect
    shadow?: boolean
  }
  region?: RegionGeometry
  text?: AnnotationText
  screenshot: Screenshot
}

export type DraftTarget =
  | { kind: 'post'; key: 'post:new'; label: string }
  | { kind: 'comment'; key: `comment:${string}`; label: string }

export type DraftAttachment = {
  visibility?: 'inherit' | 'admins_only'
  id: string
  name: string
  type: string
  size: number
  blob?: Blob
}

export type Draft = {
  version: 1
  key: string
  target: DraftTarget
  category: string
  visibility?: 'public' | 'admins_only'
  pendingPost?: {
    commandId: string
    partitionKey: string
    marks?: Array<{ item: Annotation; imageUploadRef?: string; thumbnailUploadRef?: string }>
    environment?: {
      browser: string
      os: string
      width: number
      height: number
      appVersion?: string
    }
    files?: Array<DraftAttachment & { uploadRef?: string }>
    path: string
    category: string
    visibility?: 'public' | 'admins_only'
    body: string
  }
  title: string
  body: string
  annotations: Annotation[]
  attachments: DraftAttachment[]
  updatedAt: number
}

export type AnnotationView = {
  annotation: Annotation
  live: boolean
  history: boolean
  rects: ViewportRect[]
  outer?: ViewportRect
  selected: boolean
}

export type AnnotationMode = 'marking' | 'viewing'
