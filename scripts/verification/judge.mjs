import { assertPlan, digest } from './plan.mjs'

const identity = ['workspaceId', 'baseCommit', 'candidateCommit', 'workspaceDigest', 'planDigest']
const nativeFields = ['workflow', 'run', 'job', 'attempt']
const safeId = (value) =>
  typeof value === 'string' && /^[a-zA-Z0-9][a-zA-Z0-9_.:-]{0,127}$/.test(value)
const natural = (value) => Number.isSafeInteger(value) && value >= 0
const keyValid = (key) =>
  typeof key === 'string' && key.trim() && key.length <= 1024 && !/[\x00-\x1f\x7f]/.test(key)
const matches = (left, right, fields) => fields.every((field) => left?.[field] === right?.[field])

function validRecord(record) {
  return (
    keyValid(record?.key) &&
    ['passed', 'failed', 'skipped', 'excluded', 'cancelled', 'unknown'].includes(record.status) &&
    natural(record.retry) &&
    Number.isFinite(record.durationMs) &&
    record.durationMs >= 0 &&
    typeof record.sampleValid === 'boolean' &&
    Array.isArray(record.steps) &&
    record.steps.every(safeId) &&
    new Set(record.steps).size === record.steps.length &&
    (record.errorRef === undefined || safeId(record.errorRef))
  )
}

function validReport(report, producer, bind) {
  return (
    matches(report, bind, [...identity, 'verificationId', 'attempt']) &&
    matches(report, producer, ['runner', 'shard', 'side']) &&
    matches(report.native, producer.native, nativeFields) &&
    /^[a-f0-9]{64}$/.test(report.artifactDigest) &&
    ['finished', 'blocked', 'running', 'cancelled', 'unknown'].includes(report.status) &&
    (report.exitCode === null || natural(report.exitCode)) &&
    ['passed', 'failed', 'pending', 'none'].includes(report.cleanup) &&
    (report.reason === undefined || safeId(report.reason)) &&
    (report.budget === undefined ||
      ['warning', 'incomparable', 'passed', 'failed'].includes(report.budget)) &&
    Array.isArray(report.records) &&
    report.records.every(validRecord)
  )
}

function groupByKey(entries) {
  const groups = new Map()
  for (const entry of entries) {
    if (!groups.has(entry.key)) groups.set(entry.key, [])
    groups.get(entry.key).push(entry)
  }
  return groups
}

function verdict(issues) {
  return (
    ['failed', 'unknown', 'incomplete'].find((status) =>
      issues.some((issue) => issue.status === status),
    ) ?? 'passed'
  )
}

function assess(producer, report, cleanupRequired, result, runner, duplicate, released) {
  const { producerId, required, items } = producer
  const issues = []
  const add = (status, code, details = {}) => {
    const issue = { producerId, code, status, ...details }
    issues.push(issue)
    if (status === 'failed') result.failures.push(issue)
    if (!required || status === 'warning') result.warnings.push(issue)
    result.reasons.push(issue)
  }
  const planned = groupByKey(items)
  const actual = groupByKey(report?.records ?? [])
  const finished = report?.status === 'finished'
  const normal = finished && report.exitCode === 0
  const cleanup = report?.cleanup ?? (released ? 'passed' : 'none')
  const cleanupPending = cleanupRequired && (cleanup !== 'passed' || duplicate)
  if (cleanupPending) result.cleanupPending = true
  if (!report) add('incomplete', 'missing-report')
  else if (report.status === 'unknown' || (finished && report.exitCode === null))
    add('unknown', 'unknown-exit')
  else if (!finished)
    add('incomplete', report.status, report.reason ? { reason: report.reason } : {})
  else if (!normal)
    add('failed', 'runner-exit', {
      exitCode: report.exitCode,
      ...(report.reason ? { reason: report.reason } : {}),
    })
  if (cleanupPending) add('incomplete', 'cleanup-required', { cleanup })
  if (report?.budget === 'failed') add('failed', 'budget')
  if (['warning', 'incomparable'].includes(report?.budget)) add('warning', report.budget)
  if (!items.length) add(producer.runner === 'system' ? 'failed' : 'incomplete', 'empty-selection')

  const executions = new Map()
  for (const [key, records] of actual) {
    const attempts = records
      .slice()
      .sort((a, b) => a.retry - b.retry)
      .map(({ status, retry, durationMs, steps, sampleValid, errorRef }) => ({
        status,
        retry,
        durationMs,
        steps,
        sampleValid,
        ...(errorRef ? { errorRef } : {}),
      }))
    const last = attempts.at(-1)
    const extra = !planned.has(key)
    const ambiguous = planned.get(key)?.length > 1
    const invalidRetry = attempts.some(
      (record, index) =>
        record.retry !== index ||
        index > producer.maxRetries ||
        (index > 0 && attempts[index - 1].status !== 'failed'),
    )
    const execution = { key, attempts, extra, completed: false, accepted: false }
    executions.set(key, execution)
    if (extra)
      result.extra.push({
        producerId,
        key,
        status: invalidRetry ? 'unknown' : last.status,
        reason: 'outside-plan',
      })
    if (ambiguous || invalidRetry) {
      if (
        finished &&
        producer.maxRetries === 0 &&
        attempts.some((record) => record.status === 'failed' && record.retry === 0)
      ) {
        add('failed', 'execution', { key, retry: 0 })
      }
      add('unknown', ambiguous ? 'ambiguous-key' : 'invalid-retry', { key })
      continue
    }
    if (last.status === 'failed' && (finished || last.retry === producer.maxRetries)) {
      add('failed', 'execution', {
        key,
        retry: last.retry,
        ...(last.errorRef ? { errorRef: last.errorRef } : {}),
      })
    } else if (last.status === 'unknown') add('unknown', 'unknown-result', { key })
    else if (last.status !== 'passed') add('incomplete', last.status, { key })
    execution.completed = !duplicate && last.status === 'passed' && report.status !== 'unknown'
    execution.accepted = execution.completed && normal && !cleanupPending
  }

  const targets = []
  let completed = 0
  for (const [key, instances] of planned) {
    const records = actual.get(key) ?? []
    const execution = executions.get(key)
    const last = execution?.attempts.at(-1)
    const ambiguous = instances.length > 1
    if (ambiguous && !records.length) add('unknown', 'ambiguous-key', { key })
    const observed = new Set(ambiguous ? [] : last?.steps)
    let complete = execution?.completed === true
    for (const item of instances) {
      const sampled = !item.sampleRequired || last?.sampleValid === true
      const checks = item.targets.map(({ id, steps }) => {
        const missingSteps = steps.filter((step) => !observed.has(step))
        const done = execution?.completed === true && sampled && !missingSteps.length
        targets.push({ key, id, passed: done && execution.accepted, missingSteps })
        return missingSteps.length === 0
      })
      if (!sampled || checks.includes(false)) complete = false
      if (last && !sampled) add('incomplete', 'invalid-sample', { key })
      if (last && checks.includes(false)) {
        add('incomplete', 'missing-steps', { key })
      }
    }
    if (execution) {
      execution.completed = complete
      execution.accepted = complete && execution.accepted
    }
    if (complete) completed++
    if (!execution?.accepted) {
      const count = ambiguous ? Math.max(0, instances.length - records.length) : 1
      for (let index = 0; index < count; index++) result.missing.push({ producerId, key, required })
      if (!last) add('incomplete', 'missing-key', { key })
    }
  }
  const counts = {
    planned: items.length,
    completed,
    accepted: [...executions.values()].filter((entry) => entry.accepted && !entry.extra).length,
  }
  runner.counts.planned += counts.planned
  runner.counts.completed += completed
  runner.counts.accepted += counts.accepted
  const status = verdict(issues)
  runner.producers.push({
    producerId,
    required,
    side: producer.side,
    shard: producer.shard,
    counts,
    verdict: status,
    cleanup,
    cleanupRequired,
    executions: [...executions.values()],
    targets,
  })
  return status
}

/**
 * 按冻结计划核销单次尝试，分别保留执行状态、强制结论与版本时效。
 * 调用方先校验计划摘要，传入已归一化的原生报告和无法确认版本的生产者。
 */
export function judge(
  plan,
  bind,
  reports,
  { state = 'finished', freshness = 'current', untrusted = [] } = {},
) {
  if (
    !['planned', 'running', 'finished', 'cancelled', 'unknown'].includes(state) ||
    !['current', 'stale', 'unknown'].includes(freshness)
  ) {
    throw new Error('无效执行状态或版本时效')
  }
  assertPlan(plan)
  const result = {
    state,
    freshness,
    scope: plan.scope,
    counts: { planned: 0, completed: 0, accepted: 0 },
    runners: [],
    missing: [],
    extra: [],
    failures: [],
    warnings: [],
    reasons: [],
    cleanupPending: false,
  }
  const producers = new Map(plan.producers.map((producer) => [producer.producerId, producer]))
  const rejected = new Set(untrusted)
  const duplicates = new Set()
  const accepted = new Map()
  const issues = []
  const uncertain = new Set()
  const reject = (code, producerId) => {
    const issue = { code, status: 'unknown', ...(producerId ? { producerId } : {}) }
    issues.push(issue)
    result.reasons.push(issue)
    uncertain.add(producerId)
  }
  const bound =
    matches(plan, bind, identity) &&
    safeId(bind?.verificationId) &&
    natural(bind.attempt) &&
    bind.attempt > 0
  if (!bound) reject('binding-mismatch')
  for (const id of untrusted) reject('untrusted-version', safeId(id) ? id : undefined)
  for (const report of reports) {
    const producer = producers.get(report?.producerId)
    if (!producer || !bound || !validReport(report, producer, bind)) {
      reject('identity-mismatch', producer?.producerId)
    } else if (accepted.has(producer.producerId)) {
      const previous = accepted.get(producer.producerId)
      const same = digest(previous) === digest(report)
      reject(same ? 'duplicate-shard' : 'conflicting-shard', producer.producerId)
      if (same) duplicates.add(producer.producerId)
      else rejected.add(producer.producerId)
    } else accepted.set(producer.producerId, report)
  }
  const runners = new Map()
  const cleanupOwners = new Set(
    plan.resources.filter((resource) => resource.cleanupRequired).map((resource) => resource.owner),
  )
  for (const producer of plan.producers) {
    const { producerId, runner, required } = producer
    if (!runners.has(runner))
      runners.set(runner, {
        runner,
        counts: { planned: 0, completed: 0, accepted: 0 },
        producers: [],
      })
    const group = runners.get(runner)
    const report = rejected.has(producerId) ? undefined : accepted.get(producerId)
    const cleanupRequired = producer.cleanupRequired || cleanupOwners.has(producerId)
    const status = assess(
      producer,
      report,
      cleanupRequired,
      result,
      group,
      duplicates.has(producerId),
      // 版本漂移不能核销测试。已绑定到此次尝试、唯一且正常结束的原生清理回执仍然有效。
      !report &&
        untrusted.includes(producerId) &&
        reports.filter((row) => row?.producerId === producerId).length === 1 &&
        accepted.get(producerId)?.status === 'finished' &&
        accepted.get(producerId)?.exitCode === 0 &&
        accepted.get(producerId)?.cleanup === 'passed',
    )
    if (uncertain.has(producerId) && status !== 'failed') group.producers.at(-1).verdict = 'unknown'
    if (required || status === 'unknown') issues.push({ status })
  }
  for (const group of runners.values()) {
    group.verdict = verdict(
      group.producers
        .filter((producer) => producer.required || producer.verdict === 'unknown')
        .map((producer) => ({ status: producer.verdict })),
    )
    result.counts.planned += group.counts.planned
    result.counts.completed += group.counts.completed
    result.counts.accepted += group.counts.accepted
    result.runners.push(group)
  }
  if (
    !result.counts.planned ||
    !plan.producers.some((p) => p.required && p.items.length) ||
    state !== 'finished'
  ) {
    const issue = {
      status: state === 'unknown' ? 'unknown' : 'incomplete',
      code: !result.counts.planned
        ? 'empty-plan'
        : !plan.producers.some((p) => p.required && p.items.length)
          ? 'no-required-checks'
          : state,
    }
    issues.push(issue)
    result.reasons.push(issue)
  }
  for (const gap of plan.systemGaps ?? []) {
    const issue = {
      code: 'system-gap',
      status: 'failed',
      ...(safeId(gap.id) ? { id: gap.id } : {}),
    }
    result.failures.push(issue)
    result.reasons.push(issue)
    issues.push(issue)
  }
  result.verdict = verdict(issues)
  return result
}
