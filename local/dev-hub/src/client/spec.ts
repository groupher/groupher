import type { TGitDiffScope } from '@shared/contracts'

export type THubViewMode = 'list' | 'flow'

export type THubDrawer =
  | { type: 'git'; scope: TGitDiffScope }
  | { type: 'infra' }
  | { type: 'metrics'; serviceId: string }
  | { type: 'config'; serviceId: string }
  | { type: 'dependencies'; serviceId: string }
  | { type: 'external'; serviceId: string }
  | null
