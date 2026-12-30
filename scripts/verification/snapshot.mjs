import { readEvents } from './events.mjs'
import { judge } from './judge.mjs'
import { fixedAdmission, provenance } from './workspace.mjs'

function pick(obj, keys) {
  const fields = {}
  for (const key of keys) {
    if (!Object.hasOwn(obj, key)) continue
    const value = obj[key]
    if (value !== null && typeof value === 'object') throw new Error('证据标识必须为标量')
    fields[key] = value
  }
  return fields
}
const versionKeys = ['workspaceId', 'candidateCommit', 'workspaceDigest']
const reportKeys = [
  ...versionKeys,
  'verificationId',
  'attempt',
  'planDigest',
  'baseCommit',
  'producerId',
  'runner',
  'side',
  'shard',
  'status',
  'exitCode',
  'cleanup',
  'reason',
  'artifactDigest',
  'budget',
]
const recordKeys = ['key', 'status', 'retry', 'durationMs', 'sampleValid', 'errorRef']

// 这里只接收已归一的原生证据。原始异常、日志、路径和实例上下文不进入本地快照。
function reportFields(raw) {
  const report = pick(raw, reportKeys)
  report.native = pick(raw.native, ['workflow', 'run', 'job', 'attempt'])
  report.records = raw.records.map((row) => {
    if (!Array.isArray(row.steps) || !row.steps.every((step) => typeof step === 'string'))
      throw new Error('无效步骤标识')
    return { ...pick(row, recordKeys), steps: row.steps }
  })
  return report
}

function observationFields(raw) {
  return {
    ...pick(raw, ['producerId', 'coverage', 'changed']),
    version: raw.version ? pick(raw.version, versionKeys) : null,
  }
}

function checkFields(value) {
  if (Array.isArray(value)) value.forEach(checkFields)
  else if (value && typeof value === 'object') Object.values(value).forEach(checkFields)
  else if (
    typeof value === 'string' &&
    (!/^[a-zA-Z0-9][a-zA-Z0-9_.:-]{0,127}$/.test(value) || /^(?:sk-|ghp_|bearer|eyJ)/i.test(value))
  ) {
    throw new Error('请先将原生文本转换为不透明标识')
  }
}

function progress(store, plan, bind, now) {
  const streams = plan.producers.map(({ producerId }) => ({
    producerId,
    path: store.eventsPath(bind, producerId),
  }))
  const { events, watermarks, conflicts, gaps, timedOut, state, progress } = readEvents(
    streams,
    bind,
    {
      now,
      source: plan.source,
    },
  )
  for (const event of progress) {
    const expected = plan.producers.find((p) => p.producerId === event.producerId)
    if (event.planned !== expected.items.length)
      conflicts.push({ producerId: event.producerId, reason: 'plan-count' })
  }
  // 后续心跳不能抹掉首个失败引用。只采信无冲突的连续事件，结论仍由原生报告判定。
  const first = events
    .filter(
      (e) =>
        e.errorRef &&
        e.phase === 'progress' &&
        e.sequence <= watermarks[e.producerId] &&
        !conflicts.some((c) => c.producerId === e.producerId),
    )
    .sort((a, b) => a.at - b.at)[0]
  const firstFailure = first && pick(first, ['producerId', 'at', 'errorRef'])
  return {
    watermarks,
    conflicts,
    gaps,
    timedOut,
    state,
    progress,
    ...(firstFailure ? { firstFailure } : {}),
  }
}

function summarize(plan, bind, evidence, activity, state, current, now) {
  const { reports, observations } = evidence
  const version = provenance(plan, observations, current)
  const untrusted = new Set([...version.untrusted, ...activity.conflicts.map((c) => c.producerId)])
  for (const r of reports) {
    if (!version.covered.includes(r.producerId) && r.status !== 'blocked')
      untrusted.add(r.producerId)
    if (plan.mode === 'fixed' && fixedAdmission(plan, plan)) untrusted.add(r.producerId)
    if (
      r.runner === 'system' &&
      plan.policy.fixedSystem &&
      fixedAdmission(plan, plan) &&
      r.status !== 'blocked'
    )
      untrusted.add(r.producerId)
  }
  const summary = judge(plan, bind, reports, {
    state,
    freshness: version.freshness,
    untrusted: [...untrusted],
  })
  return {
    ...summary,
    ...(evidence.timeline ? { timeline: evidence.timeline } : {}),
    version: 1,
    bind,
    generatedAt: now,
    activity,
    drift: version.drift,
    monitoringGap: version.gap,
    source: plan.source,
    notApplicable: plan.notApplicable ?? [],
    comparable:
      summary.verdict === 'passed' &&
      !reports.some((r) => r.budget === 'incomparable') &&
      plan.sampling.baseline === 'comparable',
    verified:
      summary.verdict === 'passed' &&
      version.freshness === 'current' &&
      plan.source !== 'import' &&
      !plan.policy.testgraph &&
      plan.policy.profile !== 'fixture',
  }
}

/** 单一聚合者按批追加已绑定报告及版本观察，只有显式终态才允许封存。 */
export function publishAttempt(
  store,
  bind,
  { reports = [], observations = [], timeline, current, state = 'running', now = Date.now() } = {},
) {
  const before = store.read(bind)
  if (before.result) throw new Error('该尝试已封存')
  const evidence = {
    reports: [...(before.evidence?.reports ?? []), ...reports.map(reportFields)],
    observations: [
      ...(before.evidence?.observations ?? []),
      ...observations.map(observationFields),
    ],
  }
  if (current)
    evidence.observations.push({ coverage: 'checkpoint', version: pick(current, versionKeys) })
  if (timeline) {
    // 时间线只允许数值、空值和原生键摘要，不能把异常原文塞进指标。
    const validate = (value) => {
      if (value === null || (Number.isFinite(value) && value >= 0)) return
      if (typeof value === 'string' && /^(?:(?:sql|exunit|vitest):)?[a-f0-9]{64}$/.test(value))
        return
      if (Array.isArray(value)) return value.forEach(validate)
      if (value && typeof value === 'object') {
        for (const [key, child] of Object.entries(value)) {
          if (!/^[a-zA-Z][a-zA-Z0-9]{0,48}$/.test(key)) throw new Error('无效指标名')
          validate(child)
        }
        return
      }
      throw new Error('无效指标')
    }
    validate(timeline)
    evidence.timeline = timeline
  } else if (before.evidence?.timeline) evidence.timeline = before.evidence.timeline
  checkFields(evidence)
  const activity = progress(store, before.plan, bind, now)
  const seal = ['finished', 'cancelled', 'unknown'].includes(state)
  const snapshot = summarize(before.plan, bind, evidence, activity, state, current, now)
  store.publish(bind, { snapshot, evidence, ...(seal ? { result: snapshot } : {}) })
  return snapshot
}

/** 只读恢复。封存后只重新比较当前版本，事件不能覆盖封存结论。 */
export function readAttempt(store, bind, { current, now = Date.now(), scope } = {}) {
  const { result, plan, evidence, snapshot } = store.read(bind)
  if (result) {
    const { freshness } = provenance(plan, evidence.observations, current)
    return {
      ...result,
      freshness,
      verified:
        result.verified && freshness === 'current' && (scope === undefined || scope === plan.scope),
    }
  }
  const activity = progress(store, plan, bind, now)
  let state = activity.state
  // 事件只能显示进度。终态结果和清理证明由归档写入者统一提交。
  if (state === 'finished') state = 'unknown'
  if (state === 'planned' && snapshot?.state === 'running')
    state = now - snapshot.generatedAt > 30000 ? 'unknown' : 'running'
  return summarize(
    plan,
    bind,
    evidence ?? { reports: [], observations: [] },
    activity,
    state,
    current,
    now,
  )
}
