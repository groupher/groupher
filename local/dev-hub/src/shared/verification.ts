import { reconcileInstances } from '../../../../scripts/verification/instances.mjs'

export { assertionValues } from '../../../../scripts/verification/instances.mjs'

export type VerificationRow = {
  label?: string
  id: string
  attempt: number
  startedAt: number
  initiator: string
  state: string
  verdict: string
  freshness: string
  scope: string
  source: string
  candidateCommit: string
  verified: boolean
  wallMs: number | null
  firstFeedbackMs: number | null
}
export type VerificationIndex = {
  runs: VerificationRow[]
  unavailable: number
  workspaceId: string
}
type Selection = { selected: string[]; expected: string[]; unknown: string[] }
export type VerificationPlan = {
  files: { pathDigest: string; working: boolean; committed: boolean }[]
  mode: string
  changes: number
  policy: {
    profile?: string
    graph?: {
      cache: string
      mode: string
      unknown: string[]
      files: { pathDigest: string; keys: string[]; reasons: string[] }[]
    }
  }
  tools: Record<string, string>
  environment: Record<string, string | number | boolean>
  sampling: Record<string, string | number | boolean>
  producers: {
    runner: string
    producerId: string
    native: { workflow: string; run: string; job: string; attempt: number }
    items: { key: string; targets: { id: string; steps: string[] }[]; sampleRequired: boolean }[]
    selection?: {
      discovered: string[]
      invocation: string
      current: Selection
      candidate: Selection
      adopted: string[]
      added: string[]
      removed: string[]
      retained: string[]
    }
  }[]
}
type Counts = { planned: number; completed: number; accepted: number }
type Issue = {
  producerId?: string
  code: string
  status: string
  key?: string
  errorRef?: string
  reason?: string
  retry?: number
  exitCode?: number
  id?: string
}
export type VerificationProducer = {
  producerId: string
  required: boolean
  side: string
  shard: number
  counts: Counts
  verdict: string
  cleanup: string
  cleanupRequired: boolean
  executions: {
    key: string
    attempts: {
      status: string
      retry: number
      durationMs: number
      steps: string[]
      sampleValid: boolean
      errorRef?: string
    }[]
    extra: boolean
    completed: boolean
    accepted: boolean
  }[]
  targets: { key: string; id: string; passed: boolean; missingSteps: string[] }[]
}
export type VerificationTimeline = {
  startedAt: number
  firstFeedbackMs: number | null
  regressionMs: number | null
  acceptanceMs: number | null
  cleanupMs: number | null
  wallMs?: number
  windows: Record<string, [number, number]>
  compiled?: string[]
  metrics: {
    compile?: { compiledFiles: number; rootSchema: number; cmsSpec: number }
    exunit?: {
      durationMs: number
      mixStartupMs?: number
      loadMs: number
      suiteMs: number
      asyncMs: number
      syncMs: number
    }
    vitest?: { durationMs: number }
    sql?: {
      durationMs: number
      cleanupMs: number
      sqlCount: number
      sqlSamples: {
        key: string
        durationMs: number
        sqlCount: number
        fixtureMs?: number
        warmupMs?: number
      }[]
    }
  }
}
export type VerificationSnapshot = {
  state: string
  freshness: string
  scope: string
  source: string
  counts: Counts
  verdict: string
  verified: boolean
  version: number
  bind: {
    workspaceId: string
    verificationId: string
    attempt: number
    baseCommit: string
    candidateCommit: string
    workspaceDigest: string
    planDigest: string
  }
  runners: { runner: string; counts: Counts; verdict: string; producers: VerificationProducer[] }[]
  reasons: Issue[]
  warnings: Issue[]
  failures: Issue[]
  missing: { producerId: string; key: string; count?: number }[]
  extra: { producerId: string; key: string; status: string; reason: string }[]
  cleanupPending: boolean
  comparable: boolean
  drift: boolean
  monitoringGap: boolean
  generatedAt: number
  notApplicable: { runner: string; reason: string }[]
  timeline?: VerificationTimeline
  activity: {
    firstFailure?: { producerId: string; at: number; errorRef: string }
    watermarks: Record<string, number>
    progress: {
      producerId: string
      sequence: number
      at: number
      phase: string
      completed: number
      planned: number
      errorRef?: string
    }[]
    gaps: { producerId: string }[]
    conflicts: { producerId: string; reason: string }[]
    timedOut: string[]
    state: string
  }
}
export type VerificationDetail = {
  compiledFiles?: string[]
  row: VerificationRow
  plan: VerificationPlan
  snapshot: VerificationSnapshot
}

/** 按分片保留首次执行的实例数，区分原生缺项和报告中尚未核销的计划项。 */
export function selectionEvidence(
  source: VerificationPlan['producers'][number],
  snapshot: VerificationSnapshot,
) {
  const { producerId, selection } = source
  const result = snapshot.runners
    .find((group) => group.runner === source.runner)
    ?.producers.find((p) => p.producerId === producerId)
  const issues = snapshot.reasons.filter((issue) => issue.producerId === producerId)
  const adopted = selection?.adopted ?? source.items.map((item) => item.key)
  return {
    discovered: selection?.discovered,
    current: selection?.current.selected,
    candidate: selection?.candidate.selected,
    currentExpected: selection?.current.expected,
    candidateExpected: selection?.candidate.expected,
    adopted,
    ...reconcileInstances(adopted, result?.executions, issues),
    added: selection?.added,
    removed: selection?.removed,
    retained: selection?.retained,
    currentUnknown: selection?.current.unknown,
    candidateUnknown: selection?.candidate.unknown,
    unaccepted: snapshot.missing
      .filter((issue) => issue.producerId === producerId)
      .map((issue) => issue.key),
  }
}
