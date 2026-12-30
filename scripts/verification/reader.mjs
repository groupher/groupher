import { realpathSync } from 'node:fs'
import { isAbsolute, join } from 'node:path'
import { digest as workspaceHash } from '../scenarios/select.mjs'
import { binding, digest } from './plan.mjs'
import { readAttempt } from './snapshot.mjs'
import { openStore } from './store.mjs'
import { inspectWorkspace } from './workspace.mjs'

const uuid = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/
const sha = /^[a-f0-9]{64}$/
const runner = /^(compile|exunit|sql|vitest|system|e2e)$/
const knownKey =
  /^(?:(?:compile|exunit|sql|vitest|system|e2e):[a-f0-9]{64}|compile:backend-api|(?:compile|exunit|sql|vitest|system)-request|comment\.page)$/
const knownTarget = /^(comment\.page|passport\.loaded-scope)$/
const knownRef =
  /^(?:failure-[a-f0-9]{64}-(?:true-false|false-true))$|^(?:failure-|(?:compile|exunit|sql|vitest|system|e2e):)?[a-f0-9]{64}$/
// 非内置标识统一映射为摘要，跨计划和快照保持同一关联键。
const opaque = (known) => (value) =>
  typeof value !== 'string' ? undefined : known.test(value) ? value : digest(value)
const key = opaque(knownKey)
const target = opaque(knownTarget)
const ref = opaque(knownRef)
const producerId = opaque(runner)
const version = /^(?:unknown|\d{1,5}(?:\.\d{1,5}){0,3})$/
const number = (n) => Number.isFinite(n) && n >= 0
const integer = (n) => Number.isSafeInteger(n) && n >= 0
const bool = (v) => typeof v === 'boolean'
const nullable = (n) => n === null || number(n)
const interval = (v) => Array.isArray(v) && v.length === 2 && number(v[0]) && number(v[1])
const state = /^(planned|running|finished|cancelled|unknown)$/
const verdict = /^(passed|failed|unknown|incomplete)$/
const status = /^(passed|failed|skipped|excluded|cancelled|unknown)$/
const cleanup = /^(passed|failed|pending|none)$/
const counts = { planned: integer, completed: integer, accepted: integer }
const selection = { selected: [key], expected: [key], unknown: [key] }
const issue = {
  producerId,
  key,
  errorRef: ref,
  retry: integer,
  exitCode: integer,
  id: target,
  cleanup,
  status: /^(failed|unknown|incomplete|warning)$/,
  code: /^(missing-report|unknown-exit|blocked|running|cancelled|runner-exit|cleanup-required|budget|warning|incomparable|empty-selection|execution|ambiguous-key|invalid-retry|unknown-result|skipped|excluded|invalid-sample|missing-steps|missing-key|binding-mismatch|untrusted-version|identity-mismatch|duplicate-shard|conflicting-shard|empty-plan|no-required-checks|planned|unknown|system-gap)$/,
  reason:
    /^(resource-conflict|compile-launch|compile-error|compile-failed|system-unavailable|version-mismatch|dirty-checkout|discovery-error|runner-error|native-blocked)$/,
}
const timeline = {
  startedAt: integer,
  firstFeedbackMs: nullable,
  regressionMs: nullable,
  acceptanceMs: nullable,
  cleanupMs: nullable,
  wallMs: number,
  compiled: [sha],
  windows: Object.fromEntries(
    [
      'compile',
      'exunit',
      'sql',
      'vitest',
      'system',
      'planning',
      'exunitDiscovery',
      'sqlDiscovery',
      'vitestDiscovery',
      'compilePublication',
      'exunitPublication',
      'sqlPublication',
      'vitestPublication',
      'systemPublication',
    ].map((name) => [name, interval]),
  ),
  metrics: {
    compile: { compiledFiles: integer, rootSchema: integer, cmsSpec: integer },
    exunit: {
      durationMs: number,
      mixStartupMs: number,
      loadMs: number,
      suiteMs: number,
      asyncMs: number,
      syncMs: number,
    },
    vitest: { durationMs: number },
    sql: {
      durationMs: number,
      cleanupMs: number,
      sqlCount: integer,
      sqlSamples: [
        { key, sqlCount: integer, durationMs: number, fixtureMs: number, warmupMs: number },
      ],
    },
  },
}
const snapshotFields = {
  state,
  verdict,
  counts,
  cleanupPending: bool,
  comparable: bool,
  drift: bool,
  monitoringGap: bool,
  generatedAt: integer,
  timeline,
  runners: [
    {
      runner,
      counts,
      verdict,
      producers: [
        {
          producerId,
          required: bool,
          side: /^(candidate|baseline)$/,
          shard: integer,
          counts,
          verdict,
          cleanup,
          cleanupRequired: bool,
          executions: [
            {
              key,
              extra: bool,
              completed: bool,
              accepted: bool,
              attempts: [
                {
                  status,
                  retry: integer,
                  durationMs: number,
                  steps: [opaque(sha)],
                  sampleValid: bool,
                  errorRef: ref,
                },
              ],
            },
          ],
          targets: [{ key, id: target, passed: bool, missingSteps: [opaque(sha)] }],
        },
      ],
    },
  ],
  reasons: [issue],
  warnings: [issue],
  failures: [issue],
  missing: [{ producerId, key, required: bool }],
  extra: [{ producerId, key, status, reason: /^outside-plan$/ }],
  notApplicable: [
    { runner, reason: /^(deep-pagination-scheduled-only|not-requested|separate-fixture)$/ },
  ],
  activity: {
    firstFailure: { producerId, errorRef: ref, at: integer },
    state,
    watermarks: {},
    progress: [
      {
        producerId,
        sequence: integer,
        at: integer,
        phase: /^(start|progress|heartbeat|finish)$/,
        completed: integer,
        planned: integer,
        errorRef: ref,
      },
    ],
    gaps: [{ producerId, from: integer, to: integer }],
    conflicts: [
      { producerId, sequence: integer, reason: /^(identity|duplicate|progress|plan-count)$/ },
    ],
    timedOut: [producerId],
  },
}
const planFields = {
  policy: {
    graph: {
      cache: /^(cold|hot|polluted|version|incremental|rebuild|ci)$/,
      mode: /^(merged|priority|native)$/,
      unknown: [opaque(/^proof-(graph|bindings)$/)],
      files: [
        {
          pathDigest: sha,
          keys: [key],
          reasons: [/^(previous-failure|changed-test|source-test|resolver-hit)$/],
        },
      ],
    },
    profile: /^(comment-page|fixture)$/,
  },
  tools: { node: version, elixirVersion: version, otp: version, bun: sha, elixir: sha },
  environment: {
    platform: /^(darwin|linux|win32)$/,
    arch: /^(arm64|x64)$/,
    mix: /^test$/,
    cache: /^(existing|cold|warm)$/,
    concurrency: integer,
  },
  sampling: {
    baseline: /^(unavailable|comparable|incomparable)$/,
    scheduled: bool,
    windows: integer,
  },
  producers: [
    {
      runner,
      producerId,
      native: {
        workflow: opaque(/^local$/),
        run: opaque(/^local$/),
        job: producerId,
        attempt: integer,
      },
      items: [{ key, sampleRequired: bool, targets: [{ id: target, steps: [opaque(sha)] }] }],
      selection: {
        discovered: [key],
        invocation: /^(full|selected)$/,
        current: selection,
        candidate: selection,
        adopted: [key],
        added: [key],
        removed: [key],
        retained: [key],
      },
    },
  ],
}

// 摘要只能证明内容一致。展示层逐字段约束类型和取值，禁止透传任意元数据。
function project(value, schema) {
  if (schema instanceof RegExp)
    return typeof value === 'string' && schema.test(value) ? value : undefined
  if (typeof schema === 'function') {
    const result = schema(value)
    return typeof result === 'string' ? result : result ? value : undefined
  }
  if (Array.isArray(schema)) {
    if (!Array.isArray(value)) throw new Error('invalid array')
    return value.map((item) => {
      const result = project(item, schema[0])
      if (result === undefined) throw new Error('invalid identifier')
      return result
    })
  }
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error('invalid object')
  const output = {}
  for (const [name, field] of Object.entries(schema)) {
    if (!Object.hasOwn(value, name)) continue
    const result = project(value[name], field)
    if (result !== undefined) output[name] = result
  }
  return output
}

function detail(store, info, id, attempt, current, now) {
  const { plan, manifest } = info
  const bind = binding(plan, id, attempt)
  const raw = readAttempt(store, bind, { current, now })
  if (
    digest(raw.bind) !== digest(bind) ||
    raw.version !== 1 ||
    raw.scope !== plan.scope ||
    raw.source !== plan.source ||
    typeof raw.state !== 'string' ||
    !state.test(raw.state) ||
    typeof raw.verdict !== 'string' ||
    !verdict.test(raw.verdict) ||
    !integer(manifest.startedAt)
  )
    throw new Error('invalid snapshot')
  const snapshot = project(raw, snapshotFields)
  if (
    !snapshot.state ||
    !snapshot.verdict ||
    !integer(snapshot.counts?.planned) ||
    !integer(snapshot.counts.completed) ||
    !integer(snapshot.counts.accepted) ||
    snapshot.counts.accepted > snapshot.counts.completed ||
    snapshot.counts.completed > snapshot.counts.planned
  )
    throw new Error('invalid counts')
  if (
    !snapshot.activity?.state ||
    !snapshot.activity.progress ||
    !snapshot.activity.timedOut ||
    !snapshot.activity.gaps ||
    !snapshot.activity.conflicts ||
    !raw.activity.watermarks ||
    !bool(raw.verified)
  )
    throw new Error('invalid activity')
  if (
    !snapshot.activity ||
    !snapshot.counts ||
    !snapshot.runners ||
    !snapshot.reasons ||
    !snapshot.failures ||
    !snapshot.warnings ||
    !snapshot.missing ||
    !snapshot.extra ||
    !snapshot.notApplicable ||
    !integer(snapshot.generatedAt) ||
    !bool(snapshot.cleanupPending) ||
    !bool(snapshot.comparable) ||
    !bool(snapshot.drift) ||
    !bool(snapshot.monitoringGap)
  )
    throw new Error('invalid snapshot')
  const freshness =
    plan.source === 'import' && raw.freshness === 'current' ? 'unknown' : raw.freshness
  if (!['current', 'stale', 'unknown'].includes(freshness)) throw new Error('invalid freshness')
  const verified =
    raw.verified === true &&
    freshness === 'current' &&
    raw.state === 'finished' &&
    raw.verdict === 'passed' &&
    !plan.policy.testgraph &&
    plan.policy.profile !== 'fixture'
  Object.assign(snapshot, {
    bind,
    version: 1,
    scope: plan.scope,
    source: plan.source,
    freshness,
    verified,
  })
  snapshot.activity.watermarks = Object.fromEntries(
    plan.producers.flatMap((p) => {
      const mark = raw.activity.watermarks[p.producerId]
      return integer(mark) ? [[producerId(p.producerId), mark]] : []
    }),
  )
  const display = project(plan, planFields)
  for (const p of display.producers) {
    if (
      !p.runner ||
      !p.producerId ||
      !p.native.workflow ||
      !p.native.run ||
      !p.native.job ||
      p.items.some((i) => !i.key || i.targets.some((t) => !t.id))
    )
      throw new Error('unsupported producer')
  }
  if (snapshot.timeline) {
    for (const field of ['firstFeedbackMs', 'regressionMs', 'acceptanceMs', 'cleanupMs'])
      snapshot.timeline[field] ??= null
    snapshot.timeline.startedAt ??= manifest.startedAt
    snapshot.timeline.windows ??= {}
    snapshot.timeline.metrics ??= {}
  }
  // 标签只作展示。保留受控场景标签，其他自定义文字仅显示可区分的摘要。
  const label =
    typeof manifest.label === 'string' && manifest.label.length
      ? /^(?:评论分页|分页回归|权限回归|验证|comment[._-]page|verification)(?:[ _-]?[0-9]{1,6})?$/.test(
          manifest.label,
        )
        ? manifest.label
        : 'task-' + digest(manifest.label).slice(0, 10)
      : undefined
  const row = {
    ...(label ? { label } : {}),
    id,
    attempt,
    startedAt: snapshot.timeline?.startedAt ?? manifest.startedAt,
    initiator: ['local', 'cli', 'agent', 'hub', 'ci'].includes(manifest.initiator)
      ? manifest.initiator
      : 'unknown',
    state: snapshot.state,
    verdict: snapshot.verdict,
    freshness,
    scope: plan.scope,
    source: plan.source,
    candidateCommit: plan.candidateCommit,
    verified,
    wallMs: snapshot.timeline?.wallMs ?? null,
    firstFeedbackMs: snapshot.timeline?.firstFeedbackMs ?? null,
  }
  return {
    row,
    snapshot,
    plan: {
      ...display,
      mode: plan.mode,
      files: Array.isArray(plan.changes)
        ? plan.changes
            .filter((c) => typeof c?.pathDigest === 'string' && sha.test(c.pathDigest))
            .map((c) => ({
              pathDigest: c.pathDigest,
              working: c.working === true,
              committed: c.committed === true,
            }))
        : [],
      changes: Array.isArray(plan.changes) ? plan.changes.length : 0,
    },
  }
}

/** 按当前 checkout 只读查询尝试列表或指定尝试。无效详情统一拒绝，列表隔离损坏记录。 */
export async function readVerifications(root, { id, attempt, current, now = Date.now() } = {}) {
  if (!isAbsolute(root) || realpathSync(root) !== root || !integer(now))
    throw new Error('invalid verification workspace')
  const workspaceId = workspaceHash(root).slice(0, 16)
  const index = { runs: [], unavailable: 0, workspaceId }
  const single = id !== undefined || attempt !== undefined
  if (single && (typeof id !== 'string' || !uuid.test(id) || !integer(attempt) || !attempt))
    return null
  let store
  try {
    store = openStore(join(root, '.playwright', 'verification'), { readOnly: true })
  } catch (error) {
    if (error.code === 'ENOENT') return single ? null : index
    throw new Error('verification unavailable')
  }
  const ids = single ? [id] : store.ids()
  if (!ids.length) return index
  if (current === undefined) {
    try {
      current = inspectWorkspace(root)
    } catch {
      current = null
    }
  }
  if (current && current.workspaceId !== workspaceId)
    throw new Error('invalid verification workspace')
  for (const name of ids) {
    try {
      if (!uuid.test(name)) throw new Error('invalid id')
      const info = store.inspect(name)
      if (info.plan.workspaceId !== workspaceId) throw new Error('wrong workspace')
      if (single) {
        return detail(store, info, name, attempt, current, now)
      }
      index.unavailable += info.unavailable
      for (const n of info.numbers) {
        try {
          index.runs.push(detail(store, info, name, n, current, now).row)
        } catch {
          index.unavailable++
        }
      }
    } catch {
      if (single) return null
      index.unavailable++
    }
  }
  index.runs.sort(
    (a, b) => b.startedAt - a.startedAt || b.attempt - a.attempt || a.id.localeCompare(b.id),
  )
  return index
}
