import { detectNPlusOne } from './n-plus-one.mjs'
import { execFileSync } from 'node:child_process'
import { isSystemRun } from './seed-run.ts'
import { createHash } from 'node:crypto'
import { appendFileSync, existsSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { parseArgs } from 'node:util'

import {
  comparable,
  evaluateBudget,
  policyChanges,
  requiredByPolicy,
  same,
  validatePolicy,
  within,
} from './gate.mjs'
import { loadProfiles, loadTargetKeys } from './load.mjs'

const digest = (data) => createHash('sha256').update(JSON.stringify(data)).digest('hex')
const json = (path) => JSON.parse(readFileSync(path, 'utf8'))
const prefix = (kind) => `scenarios/budgets/${kind}.json`
const checks = ['sql', 'bundle']

function readPolicy(read) {
  const sections = checks.map((kind) => read(prefix(kind))).filter(Boolean)
  const policy = {
    budgets: sections.flatMap((part) => part.budgets),
    exceptions: sections.flatMap((part) => part.exceptions),
  }
  validatePolicy(policy)
  return policy
}

function browserAttempts(attempts) {
  const byKey = new Map()
  for (const attempt of attempts) {
    const runs = byKey.get(attempt.key) ?? []
    runs.push(attempt)
    byKey.set(attempt.key, runs)
  }
  for (const runs of byKey.values()) runs.sort((a, b) => a.attempt - b.attempt)
  return byKey
}

function browserPlanErrors(plan, declared, approved) {
  const errors = []
  for (const check of ['e2e', 'ssr']) {
    const units = plan.selected[check] ?? {}
    const ownersByKey = new Map()
    for (const [owner, checks] of Object.entries(plan.scenarios)) {
      for (const key of checks[check] ?? []) {
        const owners = ownersByKey.get(key) ?? []
        owners.push(owner)
        ownersByKey.set(key, owners)
      }
    }
    const keys = new Set([...Object.keys(units), ...ownersByKey.keys()])
    for (const key of keys) {
      const owners = units[key]?.owners
      const credited = ownersByKey.get(key) ?? []
      if (
        !Array.isArray(owners) ||
        !owners.length ||
        new Set(owners).size !== owners.length ||
        !same(owners.toSorted(), credited.toSorted())
      ) {
        errors.push(`浏览器计划归属不匹配 ${check}/${key}`)
      }
      if (check !== 'e2e' || !units[key]) continue
      const steps = units[key].requiredSteps ?? []
      const expected = declared?.[key] ?? steps
      if (
        !Array.isArray(steps) ||
        (declared && !same(steps.toSorted(), (declared[key] ?? []).toSorted())) ||
        [...expected, ...(approved[key] ?? [])].some(
          (step) => !steps.includes(step) || !credited.includes(step),
        )
      )
        errors.push(`必需浏览器步骤与计划或已批准清单不一致 e2e/${key}`)
    }
  }
  return errors
}

/** 核销每个已选原生用例和业务引用，并保留全量套件最终失败。 */
export function reconcileBrowser(plan, report, { declared, approved = {} } = {}) {
  const byKey = browserAttempts(report?.samples ?? [])
  const errors = browserPlanErrors(plan, declared, approved)
  const results = creditBrowser(plan, report?.samples ?? [], declared, approved)
  const selected = new Set([
    ...Object.keys(plan.selected.e2e ?? {}),
    ...Object.keys(plan.selected.ssr ?? {}),
  ])
  const nativeFailures = [...selected].flatMap((key) => {
    const status = byKey.get(key)?.at(-1)?.status ?? 'missing'
    return status === 'passed' ? [] : [{ key, status }]
  })
  const missing = results.filter(({ status }) => status !== 'passed')
  const misses = []
  const recovered = []
  for (const [key, runs] of byKey) {
    const final = runs.at(-1)
    if (
      report?.mode === 'full' &&
      !selected.has(key) &&
      ['failed', 'timedOut', 'interrupted'].includes(final.status)
    )
      misses.push(final)
    if (
      final.status === 'passed' &&
      runs.some(({ status }) => ['failed', 'timedOut', 'interrupted'].includes(status))
    )
      recovered.push(final)
  }
  return { results, misses, missing, nativeFailures, recovered, errors }
}

/** 按最终尝试及原生步骤结果归属浏览器证据。 */
export function creditBrowser(plan, attempts, declared, approved = {}) {
  const results = []
  const byKey = browserAttempts(attempts)
  for (const [id, checksByScenario] of Object.entries(plan.scenarios)) {
    for (const check of ['e2e', 'ssr']) {
      for (const key of checksByScenario[check] ?? []) {
        const runs = byKey.get(key) ?? []
        const final = runs.at(-1)
        let status = final?.status ?? 'missing'
        const isCommentPage = check === 'e2e' && id === 'comment.page'
        const observations =
          check === 'ssr'
            ? final?.evidence?.['ssr.post.detail']?.observations
            : isCommentPage
              ? final?.evidence?.[id]?.observations
              : undefined
        if (check === 'ssr' && status === 'passed') {
          const cold = Array.isArray(observations)
            ? observations.filter(({ cache }) => cache === 'cold-browser')
            : []
          const hasExpectedProfile =
            key === 'community.post.detail.ssr.unavailable'
              ? cold.some(
                  ({ outcome, responseStatus }) => outcome === 'deleted' && responseStatus === 200,
                ) &&
                cold.some(
                  ({ outcome, responseStatus }) => outcome === 'missing' && responseStatus === 404,
                )
              : key === 'community.post.detail.ssr.subscriber'
                ? cold.some(
                    ({ identity, outcome }) => identity === 'subscriber' && outcome === 'readable',
                  )
                : cold.length > 0
          if (!hasExpectedProfile) status = 'collection-failed'
        }
        if (isCommentPage && status === 'passed') {
          const windows = new Set(
            Array.isArray(observations)
              ? observations.map(({ mode, identity }) => mode + '/' + identity)
              : [],
          )
          if (
            observations?.length !== 4 ||
            !['offset/guest', 'offset/member', 'cursor/guest', 'cursor/member'].every((key) =>
              windows.has(key),
            )
          )
            status = 'collection-failed'
        }
        const pageSql = Array.isArray(observations)
          ? observations.map(
              ({ cache, mode, identity, outcome, responseStatus, pageSql: sample }) => {
                const window = cache
                  ? { cache, ...(identity ? { identity, outcome, responseStatus } : {}) }
                  : { profile: [mode, identity].join('/') }
                if (
                  sample?.status === 'collected' &&
                  Number.isSafeInteger(sample.count) &&
                  sample.count >= 0
                )
                  return {
                    ...window,
                    status: 'collected',
                    sqlCount: sample.count,
                  }
                return { ...window, status: 'not-collected' }
              },
            )
          : undefined
        const requiredSteps = declared?.[key] ?? plan.selected?.e2e?.[key]?.requiredSteps ?? []
        if (check === 'e2e' && (requiredSteps.includes(id) || approved[key]?.includes(id))) {
          const steps = final?.steps?.filter(({ id: stepId }) => stepId === id) ?? []
          status = !final
            ? 'missing'
            : !final.requiredSteps?.includes(id) || !steps.length
              ? 'not-executed'
              : steps.length === 1
                ? steps[0].status
                : 'collection-failed'
          if (
            status === 'passed' &&
            ['post.upvote', 'post.undo-upvote'].includes(id) &&
            !final.evidence?.[id]
          )
            status = 'collection-failed'
        }
        results.push({ id, check, key, status, ...(pageSql ? { pageSql } : {}), attempts: runs })
      }
    }
  }
  return results
}

/** 将全量浏览器对照和每个页面 SQL 窗口写入同一份 CI 摘要。 */
export function browserMarkdown({
  results,
  misses,
  missing,
  recovered = [],
  nativeFailures = [],
  errors = [],
  provenance = 'local',
}) {
  const rows = results.flatMap(({ id, pageSql = [] }) =>
    pageSql.map(({ cache, profile, identity, outcome, responseStatus, status, sqlCount }) => {
      const window = profile ?? [cache, identity, outcome, responseStatus].filter(Boolean).join('/')
      return `- ${id} · ${window} · 页面 SQL ${sqlCount ?? status}`
    }),
  )
  return [
    '## 浏览器全量对照',
    '',
    `已选引用 ${results.length}，未选中失败 ${misses.length}，未通过 ${missing.length}，重试恢复 ${recovered.length}。`,
    '',
    ...(provenance === 'bootstrap' ? ['首次接入观测。目标提交尚无已批准的汇总器。', ''] : []),
    ...missing.map(
      ({ id, key, status, attempts }) =>
        `- 必需用例 ${id} / ${key} · ${status} · 原生 ${attempts.at(-1)?.status ?? 'missing'}`,
    ),
    ...nativeFailures.map(({ key, status }) => `- 已选原生用例 ${key} · ${status}`),
    ...misses.map(({ key, status }) => `- 未选中 ${key} · ${status}`),
    ...errors.map((error) => `- ${error}`),
    ...rows,
    '',
  ].join('\n')
}

function findReport(reportList, plan, check, side, identity, errors) {
  const matches = reportList.filter((report) => report.check === check && report.side === side)
  if (matches.length > 1) errors.push(`${check}/${side} 重复结果`)
  if (matches.length !== 1) return undefined
  const [report] = matches
  if (
    report.plan !== plan.id ||
    report.commit !== plan[side] ||
    report.version !== 1 ||
    !Array.isArray(report.samples) ||
    report.samples.some(
      (sample) => !sample || typeof sample !== 'object' || Array.isArray(sample),
    ) ||
    report.artifact !== digest(report.samples) ||
    Object.entries(identity).some(([key, value]) => report[key] !== value) ||
    (check === 'system' &&
      (report.revision !== plan.revision || report.job !== (identity.job ?? 'system'))) ||
    (identity.run !== 'local' &&
      check !== 'system' &&
      report.job !== (['load', 'e2e'].includes(check) ? 'scenarios' : check))
  ) {
    errors.push(`${check}/${side} 产物身份或摘要不匹配`)
    return undefined
  }
  return report
}

function compareFingerprints(before = [], after = []) {
  const keyed = (rows) =>
    new Map(rows.map((row) => [JSON.stringify([row.source, row.fingerprint]), row]))
  const old = keyed(before)
  const current = keyed(after)
  return [...new Set([...old.keys(), ...current.keys()])]
    .flatMap((key) => {
      const before = old.get(key)?.count ?? 0
      const after = current.get(key)?.count ?? 0
      if (before === after) return []
      const { source, fingerprint } = current.get(key) ?? old.get(key)
      return [{ source, fingerprint, before, after, delta: after - before }]
    })
    .sort((left, right) => Math.abs(right.delta) - Math.abs(left.delta))
}

function compareSamples(candidate, baseline) {
  const samples = candidate?.samples ?? []
  return samples.map((sample) => {
    const matchesSample = (entry) =>
      entry.key === sample.key && same(entry.dimensions, sample.dimensions)
    const references = baseline?.samples.filter(matchesSample) ?? []
    const [base] = references
    let reason
    if (samples.filter(matchesSample).length > 1) reason = 'candidate-duplicate'
    else if (candidate.status) reason = 'execution-failed'
    else if (baseline?.status) reason = 'baseline-failed'
    else if (references.length > 1) reason = 'reference-duplicate'
    else if (!base) reason = 'reference-missing'
    else if (base.status !== 'collected' || sample.status !== 'collected')
      reason = 'collection-failed'
    else if (!comparable(base, sample, baseline, candidate)) reason = 'measurement-mismatch'
    if (reason) {
      return {
        key: sample.key,
        dimensions: sample.dimensions,
        status: 'incomparable',
        reason,
        metrics: sample.metrics,
      }
    }
    const metrics = Object.fromEntries(
      Object.entries(sample.metrics ?? {}).flatMap(([name, value]) => {
        const before = base.metrics?.[name]
        if (!Number.isFinite(before) || !Number.isFinite(value)) return []
        const delta = value - before
        return [
          [name, { before, value, delta, percent: before === 0 ? null : (100 * delta) / before }],
        ]
      }),
    )
    const priorModules = new Set(base.modules)
    const modulesAdded = sample.modules?.filter((module) => !priorModules.has(module))
    const addedPaths = Object.entries(sample.dependencies ?? {}).flatMap(([group, paths]) => {
      const added = paths.filter((path) => !priorModules.has(path.at(-1)))
      return added.length ? [{ group, paths: added }] : []
    })
    return {
      key: sample.key,
      dimensions: sample.dimensions,
      status: 'compared',
      metrics,
      documentChanged: sample.document !== base.document,
      fieldsAdded: sample.fields?.filter((field) => !base.fields?.includes(field)),
      fieldsRemoved: base.fields?.filter((field) => !sample.fields?.includes(field)),
      modulesAdded,
      ...(addedPaths.length ? { addedPaths } : {}),
      ...(sample.fingerprints || base.fingerprints
        ? { fingerprintChanges: compareFingerprints(base.fingerprints, sample.fingerprints) }
        : {}),
    }
  })
}

/** 核销当前运行的性能产物并分别计算目标分支和候选策略。 */
export function summarize({
  plan,
  reports,
  approved,
  proposed,
  identity,
  date,
  enforce = true,
  provenance = 'local',
  declared,
  approvedSamples = {},
  baselineOutcomes = {},
}) {
  const { id, ...payload } = plan
  if (plan.version !== 1 || id !== digest(payload)) throw new Error('计划摘要不匹配')
  const errors = []
  const changes = policyChanges(approved, proposed, enforce)
  const byCheck = {}
  for (const check of checks) {
    const planned = Object.keys(plan.selected[check] ?? {})
    const candidate = findReport(reports, plan, check, 'candidate', identity, errors)
    const baselineReport = findReport(reports, plan, check, 'baseline', identity, errors)
    const outcome = baselineOutcomes[check]
    const baselineFailed =
      Boolean(baselineReport?.status) ||
      outcome === 'failure' ||
      outcome === 'cancelled' ||
      (outcome === 'success' && !baselineReport)
    const baseline = baselineFailed ? { status: 1, samples: [] } : baselineReport
    const required = approved.budgets.filter(
      (rule) => rule.check === check && requiredByPolicy(rule, plan.files, plan),
    )
    const trials = proposed.budgets.filter(
      (rule) => rule.check === check && requiredByPolicy(rule, plan.files, plan),
    )
    const units = [...new Set([...planned, ...required.map(({ key }) => key)])].map((key) => {
      if (!planned.includes(key)) errors.push(`目标分支要求执行 ${check}/${key}，候选计划未选择`)
      const samples = candidate?.samples.filter((sample) => sample.key === key) ?? []
      const duplicate = samples.some((sample, index) =>
        samples.slice(0, index).some((other) => same(sample.dimensions, other.dimensions)),
      )
      if (duplicate) errors.push(`${check}/${key} 重复样本`)
      const expected = plan.selected[check]?.[key]?.expectedSamples
      const declaredSamples = declared?.[check]?.[key]
      if (
        declared &&
        planned.includes(key) &&
        (!declaredSamples || !expected || !same(expected, declaredSamples))
      )
        errors.push(`${check}/${key} 计划样本维度与清单不符`)
      if (
        check === 'sql' &&
        expected &&
        approvedSamples[key]?.some(
          (dimensions) => !expected.some((sample) => same(sample, dimensions)),
        )
      )
        errors.push(`${check}/${key} 缺少目标分支已批准的样本维度`)
      const missingSamples =
        expected?.filter(
          (dimensions) => !samples.some((sample) => same(sample.dimensions, dimensions)),
        ) ?? []
      const unexpectedSamples = expected
        ? samples
            .filter(({ dimensions }) => !expected.some((sample) => same(sample, dimensions)))
            .map(({ dimensions }) => dimensions)
        : []
      const mismatch = missingSamples.length > 0 || unexpectedSamples.length > 0
      if (mismatch)
        errors.push(
          `${check}/${key} 样本矩阵不匹配（缺少 ${missingSamples.length}，额外 ${unexpectedSamples.length}）`,
        )
      const status = duplicate
        ? 'configuration-error'
        : candidate?.status
          ? 'execution-failed'
          : !samples.length
            ? 'missing'
            : (samples.find(({ status }) => status !== 'collected')?.status ??
              (mismatch ? 'incomplete' : 'collected'))
      return {
        key,
        status,
        owners: plan.selected[check]?.[key]?.owners,
        samples: samples.length,
        ...(mismatch ? { missingSamples, unexpectedSamples } : {}),
      }
    })
    const approvedResults = required.map((rule) =>
      evaluateBudget(rule, candidate, baseline, approved.exceptions, date),
    )
    byCheck[check] = {
      status: !units.length
        ? 'not-affected'
        : units.every(({ status }) => status === 'collected')
          ? 'collected'
          : 'incomplete',
      baselineStatus: !units.length
        ? 'not-affected'
        : baselineFailed
          ? 'baseline-failed'
          : baseline
            ? 'reported'
            : 'reference-missing',
      durationMs: { candidate: candidate?.durationMs, baseline: baselineReport?.durationMs },
      ...(baselineReport?.baselineExecution
        ? { baselineExecution: baselineReport.baselineExecution }
        : {}),
      units,
      ...(check === 'sql'
        ? {
            nPlusOne: planned.flatMap((key) => {
              const dimensions = plan.selected.sql[key]?.expectedSamples ?? []
              const from = dimensions.find(
                (sample) => typeof sample.scalePath === 'string' && sample.size === 1,
              )
              const to = dimensions.find(
                (sample) => typeof sample.scalePath === 'string' && sample.size === 20,
              )
              const rule =
                required.find((rule) => rule.key === key && rule.expectedBatches) ??
                trials.find((rule) => rule.key === key && rule.expectedBatches)
              return from && to
                ? [detectNPlusOne(candidate, key, from, to, rule?.expectedBatches)]
                : []
            }),
          }
        : {}),
      comparisons: compareSamples(candidate, baseline),
      approved: approvedResults,
      proposed: trials.map((rule) =>
        evaluateBudget(rule, candidate, baseline, proposed.exceptions, date),
      ),
    }
    for (const detection of byCheck[check].nPlusOne ?? []) {
      if (
        ['missing', 'collection-failed', 'execution-failed', 'incomparable'].includes(
          detection.classification,
        )
      )
        errors.push(`sql/${detection.key}: N+1 ${detection.classification}`)
    }
    for (const result of approvedResults) {
      if (enforce && result.mode === 'strict' && !within.has(result.status)) {
        errors.push(`${check}/${result.key}/${result.metric}: ${result.status}`)
      }
    }
  }

  return {
    plan: id,
    baseline: plan.baseline,
    candidate: plan.candidate,
    revision: plan.revision,
    provenance,
    policySources: { approved: plan.baseline, proposed: plan.candidate },
    identity,
    byCheck,
    changes,
    errors,
    blocking: errors.length > 0 || changes.some((change) => change.blocking),
  }
}

/** 计划中的每个 System 键对应一份独立分片，按所属目标逐项核销。 */
export function summarizeSystem(plan, reports, identity) {
  const { id, ...payload } = plan
  if (plan.version !== 1 || id !== digest(payload)) throw new Error('计划摘要不匹配')
  const tasks = plan.selected.system ?? {}
  const errors = []
  const results = (plan.systemGaps ?? []).map((gap) => ({ ...gap, status: 'missing' }))
  const parts = reports.filter((report) => report.check === 'system')
  for (const part of parts) {
    if (part.side !== 'candidate') errors.push(`System 对照侧错误 ${part.shard}`)
    if (!Object.hasOwn(tasks, part.shard)) errors.push(`未知 System 分片 ${part.shard}`)
  }
  for (const [key, task] of Object.entries(tasks)) {
    const matches = parts.filter((part) => part.shard === key)
    if (matches.length > 1) errors.push(`System 重复分片 ${key}`)
    const report =
      matches.length === 1
        ? findReport(matches, plan, 'system', 'candidate', identity, errors)
        : undefined
    const sample = report?.samples[0]
    const steps = new Map()
    if (
      task.environment &&
      (report?.environment !== task.environment ||
        !isSystemRun(report.seedRun) ||
        !report.instanceId ||
        report.cleanup !== 'cleaned' ||
        report.blocked)
    )
      errors.push(`System 受管环境或清理证据缺失 ${key}`)
    let valid =
      report?.samples.length === 1 &&
      sample.key === key &&
      ['passed', 'failed'].includes(sample.status) &&
      Array.isArray(sample.steps)
    if (valid) {
      for (const item of sample.steps) {
        if (
          !task.steps.includes(item?.step) ||
          steps.has(item.step) ||
          !['passed', 'failed'].includes(item.status)
        ) {
          valid = false
          break
        }
        steps.set(item.step, item.status)
      }
    }
    if (!valid) errors.push(`System 分片缺失或无效 ${key}`)
    else {
      if (report.status !== 0 || sample.status !== 'passed') errors.push(`System 执行失败 ${key}`)
      for (const step of task.steps) {
        if (steps.get(step) !== 'passed') errors.push(`System 步骤未通过 ${key}/${step}`)
      }
    }
    if (!task.requirements?.length) errors.push(`System 分片缺少验收项 ${key}`)
    for (const item of task.requirements ?? []) {
      const evidence = item.steps.map((step) => ({
        step,
        status: valid ? (steps.get(step) ?? 'not_run') : 'not_run',
      }))
      const status =
        report?.blocked && !sample
          ? 'blocked'
          : evidence.some((step) => step.status === 'failed')
            ? 'failed'
            : evidence.length && evidence.every((step) => step.status === 'passed')
              ? 'passed'
              : 'not_run'
      results.push({ id: item.id, name: item.name, key, status, steps: evidence })
    }
  }
  const count = Object.keys(tasks).length
  if (!results.length) errors.push('System 计划没有验收项')
  return {
    plan: id,
    count,
    results,
    errors,
    passed: !errors.length && results.every((item) => item.status === 'passed'),
  }
}

/** 核对交错负载窗口，比较同轮且同口径的结果。 */
export function summarizeLoad(plan, reports, identity) {
  const { id, ...payload } = plan
  if (plan.version !== 1 || id !== digest(payload)) throw new Error('计划摘要不匹配')
  const errors = []
  const selected = Object.keys(plan.selected.load ?? {})
  const keys = loadTargetKeys
  const missing = keys.filter((key) => !selected.includes(key))
  const unexpected = selected.filter((key) => !keys.includes(key))
  if (!keys.length || missing.length || unexpected.length) {
    errors.push(
      `定期 Load 计划与目标清单不符（缺少 ${missing.join('、') || '无'}，额外 ${unexpected.join('、') || '无'}）`,
    )
  }
  const warmMetrics = ['requests', 'failure-rate', 'throughput-rps', 'p50-ms', 'p95-ms', 'p99-ms']
  const probeMetrics = ['requests', 'failure-rate', 'mean-first-ms']
  if (reports.some(({ round }) => !['1', '2'].includes(round))) {
    errors.push('发现未知的定期 Load 窗口')
  }
  const windows = ['1', '2'].map((round) => {
    const items = reports.filter((report) => report.round === round)
    const candidate = findReport(items, plan, 'load', 'candidate', identity, errors)
    const baseline = findReport(items, plan, 'load', 'baseline', identity, errors)
    if (!candidate || candidate.status) errors.push(`候选 Load 窗口 ${round} 缺失或失败`)
    if (candidate?.samples.some(({ key }) => !keys.includes(key))) {
      errors.push(`候选 Load 窗口 ${round} 含清单外的目标`)
    }
    const comparisons = keys.flatMap((key) => {
      const samples = candidate?.samples.filter((sample) => sample.key === key) ?? []
      const expected = loadProfiles(key)
      const profiles = samples[0]?.profiles ?? []
      const references = baseline?.samples.filter((sample) => sample.key === key) ?? []
      const matching = (items, dimensions) =>
        items.filter((item) => same(item.dimensions, dimensions))
      if (samples.length !== 1 || profiles.length !== expected.length) {
        errors.push(`候选 Load 窗口 ${round} 的 ${key} 采集不完整`)
      }
      return expected.map((dimensions) => {
        const measured = matching(profiles, dimensions)
        const matches = matching(references[0]?.profiles ?? [], dimensions)
        const [profile] = measured
        const [reference] = matches
        const metrics = dimensions.cache === 'fresh-api' ? probeMetrics : warmMetrics
        const complete = (item) =>
          item?.status === 'collected' &&
          metrics.every((metric) => Number.isFinite(item.metrics?.[metric]))
        const validCandidate = measured.length === 1 && complete(profile)
        if (!validCandidate)
          errors.push(
            `候选 Load 窗口 ${round} 的 ${key} 并发 ${dimensions.concurrency} 缺失、重复或失败`,
          )
        const canCompare =
          samples.length === 1 &&
          validCandidate &&
          references.length === 1 &&
          matches.length === 1 &&
          complete(reference) &&
          !candidate.status &&
          !baseline.status &&
          !!samples[0].document &&
          same(samples[0].document, references[0].document) &&
          comparable(references[0], samples[0], baseline, candidate)
        return {
          key,
          dimensions,
          status: canCompare ? 'compared' : 'incomparable',
          reason: !validCandidate
            ? (profile?.reason ??
              (profile?.status === 'collected' ? 'candidate-incomplete' : profile?.status) ??
              'candidate-missing')
            : !baseline
              ? 'reference-missing'
              : canCompare
                ? undefined
                : 'conditions-mismatch',
          metrics: Object.fromEntries(
            metrics.map((name) => {
              const value = profile?.metrics?.[name] ?? null
              const before = canCompare ? reference.metrics[name] : null
              return [
                name,
                {
                  value,
                  before,
                  delta: Number.isFinite(value) && Number.isFinite(before) ? value - before : null,
                },
              ]
            }),
          ),
        }
      })
    })
    return { round, comparisons }
  })
  return { plan: id, baseline: plan.baseline, candidate: plan.candidate, identity, windows, errors }
}

function loadMarkdown(summary) {
  const fmt = (value) => (Number.isFinite(value) ? Number(value.toFixed(4)) : '—')
  return [
    '## 定期负载基准与候选对照',
    '',
    ...(summary.provenance === 'bootstrap'
      ? ['首次接入观测。目标提交尚无已批准的汇总器。', '']
      : []),
    `基准 \`${summary.baseline}\` · 候选 \`${summary.candidate}\` · 计划 \`${summary.plan}\``,
    '',
    '| 窗口 | 执行键 | 缓存口径 | 并发 | 指标 | 基准 | 候选 | 增量 | 结果 |',
    '| --- | --- | --- | ---: | --- | ---: | ---: | ---: | --- |',
    ...summary.windows.flatMap(({ round, comparisons }) =>
      comparisons.flatMap(({ key, dimensions, status, reason, metrics }) =>
        Object.entries(metrics).map(
          ([name, { before, value, delta }]) =>
            `| ${round} | ${key} | ${dimensions.cache} | ${dimensions.concurrency} | ${name} | ${fmt(before)} | ${fmt(value)} | ${fmt(delta)} | ${reason ?? status} |`,
        ),
      ),
    ),
    ...summary.errors.map((error) => `- ${error}`),
    '',
  ].join('\n')
}

function metricCell(metric, value) {
  if (value === undefined || value === null) return '—'
  return metric.endsWith('-kb') ? `${Number(value.toFixed(3))} KB` : value
}

function diagnosticRows({
  key,
  dimensions,
  fieldsAdded,
  fieldsRemoved,
  fingerprintChanges,
  addedPaths,
}) {
  const label = `${key} · ${JSON.stringify(dimensions)}`
  return [
    ...(fieldsAdded?.length ? [`- ${label} · 新增字段 ${fieldsAdded.join(', ')}`] : []),
    ...(fieldsRemoved?.length ? [`- ${label} · 移除字段 ${fieldsRemoved.join(', ')}`] : []),
    ...(fingerprintChanges ?? [])
      .slice(0, 3)
      .map(
        ({ source, fingerprint, before, after }) =>
          `- ${label} · ${source ?? 'SQL'} 指纹 \`${fingerprint}\` · ${before} → ${after} 次`,
      ),
    ...(addedPaths ?? []).map(
      ({ group, paths }) =>
        `- ${label} · ${group} 新增 ${paths.length} 个模块 · ${paths[0].join(' → ')}`,
    ),
  ]
}

function nPlusOneDetails(row) {
  const fmtDelta = (delta) => (delta > 0 ? `+${delta}` : String(delta))
  const groupLabel = (source, verb) => `${row.operation} · ${source ?? 'SQL'} · ${verb}`
  const describe = (entry) =>
    `  - \`${entry.fingerprint}\` · 执行 ${entry.counts.join(' → ')}（${fmtDelta(entry.delta)}） · 参数组合 ${entry.bindings.map((value) => value ?? '未知').join(' → ')} · ${entry.classification}${entry.note ? ` · ${entry.note}` : ''}`
  const details = []
  for (const group of row.sources ?? []) {
    if (!group.increases && !group.decreases && !group.fixedRepeated) continue
    const entries = row.fingerprints.filter(
      (entry) => entry.source === group.source && entry.verb === group.verb,
    )
    details.push(
      `- ${groupLabel(group.source, group.verb)} · 总量 ${group.counts.join(' → ')}（净增 ${fmtDelta(group.delta)}）${group.possibleShapeChange ? ' · 可能的查询形态变化，待核实' : ''}`,
    )
    details.push(...entries.filter((entry) => entry.delta !== 0).map(describe))
    const repeated = entries.filter((entry) => entry.classification === 'repeated')
    if (repeated.length) {
      details.push('  - 固定重复查询')
      details.push(...repeated.map(describe))
    }
  }
  return details
}

/** 生成供本地命令和 GitHub Actions 共用的性能摘要。 */
export function markdown(summary) {
  return [
    '## 业务场景性能',
    '',
    `基准 \`${summary.baseline}\` · 候选 \`${summary.candidate}\` · 计划 \`${summary.plan}\``,
    '',
    ...(summary.provenance === 'candidate-observation'
      ? ['候选汇总器首次接入观测（Report-only）。已批准策略来自目标提交；候选策略单独试算。', '']
      : []),
    ...(summary.revision ? [`候选内容摘要 \`${summary.revision}\``, ''] : []),
    ...(summary.provenance === 'bootstrap'
      ? ['首次接入观测。目标提交尚无已批准的汇总器。', '']
      : []),
    '| 执行器 | 候选结果 | 基线结果 | 候选耗时 ms | 基准耗时 ms |',
    '| --- | --- | --- | ---: | ---: |',
    ...Object.entries(summary.byCheck).map(
      ([check, result]) =>
        `| ${check} | ${result.status} | ${result.baselineStatus} | ${result.durationMs.candidate ?? '—'} | ${result.durationMs.baseline ?? '—'} |`,
    ),
    '',
    ...(summary.byCheck.sql?.baselineExecution
      ? [
          `目标版本 SQL 执行子计划 \`${summary.byCheck.sql.baselineExecution.plan}\`，未登记 case：${summary.byCheck.sql.baselineExecution.unavailableCases.join(', ') || '无'}`,
          '',
        ]
      : []),
    ...(summary.byCheck.sql?.nPlusOne?.length
      ? [
          '## N+1 Regression Detection（Report-only）',
          '',
          '| Operation | Identity | Records | SQL | Delta | Result |',
          '| --- | --- | --- | --- | --- | --- |',
          ...summary.byCheck.sql.nPlusOne.map(
            (row) =>
              `| ${row.operation ?? row.key} | ${row.identity ?? '—'} | ${row.records.join(' → ')} | ${row.sql?.join(' → ') ?? '—'} | ${row.sql ? row.sql[1] - row.sql[0] : '—'} | ${row.classification} |`,
          ),
          '',
          ...summary.byCheck.sql.nPlusOne.flatMap(nPlusOneDetails),
          '',
        ]
      : []),
    '| 执行键 | 样本 | 指标 | 基线 | 候选 | 增量 | 比较结果 |',
    '| --- | --- | --- | ---: | ---: | ---: | --- |',
    ...Object.values(summary.byCheck).flatMap(({ comparisons }) =>
      comparisons.flatMap(({ key, dimensions, status, reason, metrics }) => {
        const sample = JSON.stringify(dimensions)
        if (status !== 'compared') {
          const entries = Object.entries(metrics ?? {})
          return entries.length
            ? entries.map(
                ([metric, value]) =>
                  `| ${key} | ${sample} | ${metric} | — | ${metricCell(metric, value)} | — | ${reason} |`,
              )
            : [`| ${key} | ${sample} | — | — | — | — | ${reason} |`]
        }
        return Object.entries(metrics).map(
          ([metric, { before, value, delta }]) =>
            `| ${key} | ${sample} | ${metric} | ${metricCell(metric, before)} | ${metricCell(metric, value)} | ${metricCell(metric, delta)} | ${status} |`,
        )
      }),
    ),
    '',
    '| 执行键 | 样本 | 指标 | 预算来源 | 比较 | 基线 | 候选 | 增量 | 预算 | 结果 |',
    '| --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | --- |',
    ...Object.values(summary.byCheck).flatMap((result) =>
      ['approved', 'proposed'].flatMap((source) =>
        result[source].map(
          (rule) =>
            `| ${rule.key} | ${JSON.stringify(rule.dimensions)} | ${rule.metric} | ${source} | ${rule.comparison} | ${metricCell(rule.metric, rule.before)} | ${metricCell(rule.metric, rule.value)} | ${metricCell(rule.metric, rule.delta)} | ${metricCell(rule.metric, rule.limit)} | ${rule.status} |`,
        ),
      ),
    ),
    '',
    ...Object.values(summary.byCheck).flatMap(({ units }) =>
      units.map(({ key, status }) => `- ${key} · ${status}`),
    ),
    '',
    ...Object.values(summary.byCheck).flatMap(({ comparisons }) =>
      comparisons.flatMap(diagnosticRows),
    ),
    ...summary.changes.map(({ id, change }) => `- 策略 ${change} ${id ?? ''}`),
    ...summary.errors.map((error) => `- ${error}`),
    '',
  ].join('\n')
}

if (import.meta.main) {
  const { values } = parseArgs({
    options: {
      plan: { type: 'string' },
      artifacts: { type: 'string' },
      output: { type: 'string' },
      browser: { type: 'boolean' },
      system: { type: 'boolean' },
      load: { type: 'boolean' },
      provenance: { type: 'string', default: 'local' },
    },
  })
  const provenance = values.provenance
  if (!['local', 'target-branch', 'bootstrap', 'candidate-observation'].includes(provenance))
    throw new Error('未知汇总器来源')
  const plan = json(values.plan)
  const { id, ...payload } = plan
  if (plan.version !== 1 || id !== digest(payload)) throw new Error('计划摘要不匹配')
  if (process.env.GITHUB_ACTIONS === 'true' && plan.revision !== plan.candidate)
    throw new Error('CI 计划必须绑定候选提交')
  if (process.env.GITHUB_ACTIONS === 'true' && !values.load) {
    const checked = execFileSync(
      'git',
      ['diff', '--no-renames', '--name-only', '-z', plan.baseline, plan.candidate],
      { encoding: 'utf8' },
    )
      .split('\0')
      .filter(Boolean)
      .sort()
    if (!same(plan.files.toSorted(), checked)) throw new Error('计划变更范围与 Git 差异不符')
  }
  const reports = existsSync(values.artifacts)
    ? readdirSync(values.artifacts, { recursive: true })
        .filter((file) => file.endsWith('/report.json') || file === 'report.json')
        .map((file) => json(join(values.artifacts, file)))
    : []
  const identity = {
    workflow: process.env.GITHUB_WORKFLOW ?? 'local',
    run: process.env.GITHUB_RUN_ID ?? 'local',
    attempt: process.env.GITHUB_RUN_ATTEMPT ?? '1',
  }
  const readBaseline = (file) => {
    try {
      return JSON.parse(
        execFileSync('git', ['show', `${plan.baseline}:${file}`], {
          encoding: 'utf8',
          stdio: ['ignore', 'pipe', 'ignore'],
        }),
      )
    } catch (error) {
      if (error.status === 128) return undefined
      throw error
    }
  }
  if (values.system) {
    const summary = summarizeSystem(plan, reports, {
      ...identity,
      job: process.env.GITHUB_JOB ?? 'system',
    })
    writeFileSync(values.output, JSON.stringify(summary, null, 2))
    console.log(JSON.stringify(summary))
    if (!summary.passed) process.exitCode = 1
  } else if (values.browser) {
    const errors = []
    const report = findReport(reports, plan, 'e2e', 'candidate', identity, errors)
    const stepsFile = 'scenarios/browser-steps.json'
    const result = reconcileBrowser(plan, report, {
      declared: json(stepsFile),
      approved: provenance === 'target-branch' ? readBaseline(stepsFile) : undefined,
    })
    const summary = { plan: plan.id, provenance, ...result, errors: [...errors, ...result.errors] }
    writeFileSync(values.output, JSON.stringify(summary, null, 2))
    if (process.env.GITHUB_STEP_SUMMARY)
      appendFileSync(process.env.GITHUB_STEP_SUMMARY, browserMarkdown(summary))
    if (
      !report ||
      report.status ||
      result.misses.length ||
      result.missing.length ||
      result.nativeFailures.length ||
      summary.errors.length
    )
      process.exitCode = 1
  } else if (values.load) {
    const summary = { ...summarizeLoad(plan, reports, identity), provenance }
    const report = loadMarkdown(summary)
    writeFileSync(values.output, JSON.stringify(summary, null, 2))
    if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, report)
    console.log(report)
    if (summary.errors.length) process.exitCode = 1
  } else {
    const approved = readPolicy(readBaseline)
    const targets = json('scripts/scenarios/bundle/targets.json')
    const declared = {
      sql: json('scenarios/sql-samples.json'),
      bundle: Object.fromEntries(
        Object.entries(targets).map(([key, { route, locale, phase, identity }]) => [
          key,
          [{ route, locale, phase, identity }],
        ]),
      ),
    }
    const proposed = readPolicy((file) => (existsSync(file) ? json(file) : undefined))
    const summary = summarize({
      plan,
      reports,
      approved,
      proposed,
      identity,
      date: new Date().toISOString().slice(0, 10),
      enforce: provenance !== 'bootstrap',
      provenance,
      declared,
      baselineOutcomes: {
        sql: process.env.SCENARIO_SQL_BASELINE_OUTCOME,
        bundle: process.env.SCENARIO_BUNDLE_BASELINE_OUTCOME,
      },
      approvedSamples: ['target-branch', 'candidate-observation'].includes(provenance)
        ? readBaseline('scenarios/sql-samples.json')
        : undefined,
    })
    writeFileSync(values.output, JSON.stringify(summary, null, 2))
    if (process.env.GITHUB_STEP_SUMMARY)
      appendFileSync(process.env.GITHUB_STEP_SUMMARY, markdown(summary))
    console.log(markdown(summary))
    if (summary.blocking) process.exitCode = 1
  }
}
