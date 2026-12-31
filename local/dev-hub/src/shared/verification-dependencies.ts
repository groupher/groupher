export type DependencyEdge = {
  from: string
  to: string
  file: string
  type: 'compile' | 'export' | 'runtime'
}

export type DependencyArchive = {
  id: string
  revision: string | null
  dirty: boolean | null
  captured: string | null
  target: string | null
  compile: boolean
  tests: boolean
}

type Ranking = { module: string; count: number }[]
type Changes<T> = { added: T[]; removed: T[] }

export type DependencyHistory = {
  unavailable: number
  archives: DependencyArchive[]
  detail?: {
    modules: string[]
    hidden: number
    edges: DependencyEdge[]
    rankings: Record<DependencyEdge['type'] | 'recompiled', Ranking>
    impact?: { files: string[] | null; tests: string[] | null }
    actual: string[] | null
    comparison?: {
      edges: Changes<DependencyEdge>
      files?: Changes<string>
      tests?: Changes<string>
    } | null
  }
}
