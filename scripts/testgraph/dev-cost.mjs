import { createHash } from 'node:crypto'
import { readFileSync, statSync } from 'node:fs'
import { join } from 'node:path'
import { performance } from 'node:perf_hooks'
import { key } from './archive.mjs'

const hash = (value) => createHash('sha256').update(value).digest('hex')
const digest = (value) => hash(JSON.stringify(value ?? null))
const unique = (values) => [...new Set(values)].sort()
const pathOK = (value) =>
  typeof value === 'string' &&
  value.length > 0 &&
  !value.startsWith('/') &&
  !value.split('/').some((part) => ['..', '.', ''].includes(part)) &&
  !value.includes('\\')
const ms = (value) => (Number.isFinite(value) && value >= 0 ? value : null)
function fileEvidence(path) {
  try {
    const stat = statSync(path)
    if (!stat.isFile() || stat.size > 32 * 1024 * 1024)
      return { state: 'unavailable', bytes: stat.size }
    return { state: 'present', bytes: stat.size, sha256: hash(readFileSync(path)) }
  } catch (error) {
    return { state: error.code === 'ENOENT' ? 'missing' : 'unavailable' }
  }
}
function nativeManifests(api, custom) {
  return Object.fromEntries(
    ['compile.elixir', 'compile.test_stale'].map((name) => [
      name,
      custom
        ? { state: 'unavailable', reason: 'non-default-build-context' }
        : fileEvidence(join(api, '_build/test/lib/groupher_server/.mix', name)),
    ]),
  )
}
function freeze(value) {
  for (const item of Object.values(value)) if (item && typeof item === 'object') freeze(item)
  return Object.freeze(value)
}
const safeOptions = new Set([
  '--exclude',
  '--include',
  '--seed',
  '--max-cases',
  '--stale',
  '--no-start',
  '--no-compile',
  '--trace',
  '--warnings-as-errors',
])

/** 只读记录本轮输入、环境与缓存证据，冻结成本计量上下文。 */
export function beginCost({
  api,
  root,
  workspace,
  version,
  snapshot,
  args,
  full,
  changed,
  dir,
  folder,
  id,
}) {
  const start = performance.now()
  const customBuild = ['MIX_BUILD_PATH', 'MIX_BUILD_ROOT', 'MIX_TARGET'].some(
    (name) => !!process.env[name],
  )
  const manifests = nativeManifests(api, customBuild)
  const discovery = fileEvidence(join(dir, 'discovery.json'))
  const changedFiles = unique((changed ?? []).filter(pathOK)).map((file) => ({
    file,
    sha256: snapshot?.files?.[file.replace(/^backend\/api\//, '')] ?? null,
  }))
  return freeze({
    schema: 1,
    id,
    root,
    api,
    folder,
    started: start,
    startedAt: Date.now(),
    version,
    head: snapshot?.head ?? null,
    tests: [...(snapshot?.tests ?? [])],
    workspace: Object.fromEntries(
      ['baseCommit', 'candidateCommit', 'workspaceDigest'].map((field) => [
        field,
        workspace?.[field] ?? null,
      ]),
    ),
    input: {
      changed: changedFiles,
      changedDigest: digest(changed ?? []),
      argsDigest: digest(args),
      options: unique((args ?? []).filter((arg) => safeOptions.has(arg))),
    },
    customBuild,
    nativeMode: full === true ? 'full' : 'stale',
    manifests,
    discovery,
    cache: {
      discovery: discovery.state === 'present' ? 'present-unverified' : 'absent',
      native: customBuild
        ? 'unavailable-custom-build'
        : manifests['compile.test_stale'].state === 'present'
          ? 'manifest-present-unverified'
          : 'manifest-absent',
    },
    environment: {
      node: process.version,
      platform: process.platform,
      arch: process.arch,
      toolEnvironmentDigest: version ?? null,
    },
    readOverheadMs: performance.now() - start,
  })
}

/** 汇总实际执行、漂移和影子范围的成本证据；缺失计时保持未知，不推算节省。 */
export function finishCost(ctx, { summary, actual, after, plan, shadow } = {}) {
  const start = performance.now(),
    reasons = []
  const rows = [],
    seen = new Set()
  if (!Array.isArray(actual)) reasons.push('missing-native-rows')
  for (const row of Array.isArray(actual) ? actual : []) {
    if (
      !row ||
      !pathOK(row.file) ||
      !['module', 'name'].every((field) => typeof row[field] === 'string' && row[field]) ||
      row.params != null ||
      !['passed', 'failed', 'skipped', 'excluded'].includes(row.status)
    ) {
      reasons.push('invalid-native-row')
      continue
    }
    const id = key(row)
    if (seen.has(id)) reasons.push('duplicate-native-identity')
    seen.add(id)
    rows.push({ file: row.file, module: row.module, name: row.name, status: row.status })
  }
  if (!after || after.head !== ctx.head) reasons.push('missing-or-drifted-after')
  const files = unique(rows.map((row) => row.file))
  if (
    ctx.nativeMode === 'full' &&
    (ctx.tests.some((file) => !files.includes(file)) ||
      files.some((file) => !ctx.tests.includes(file)))
  )
    reasons.push('full-file-scope-mismatch')
  if (ctx.nativeMode === 'stale' && !rows.length) reasons.push('unproven-empty-stale')
  if (summary?.issues?.length) reasons.push('native-issues')
  if (![0, 2].includes(summary?.exit)) reasons.push('native-exit-unverified')
  if (summary?.exit === 2 && !rows.some((row) => row.status === 'failed'))
    reasons.push('native-failure-identity-missing')
  if (summary?.exit === 0 && rows.some((row) => row.status === 'failed'))
    reasons.push('native-exit-status-mismatch')
  const counts = Object.fromEntries(
    ['passed', 'failed', 'skipped', 'excluded'].map((status) => [
      status,
      rows.filter((row) => row.status === status).length,
    ]),
  )
  const contract = compareFiles(ctx, files, shadow)
  if (contract.available && reasons.length) {
    contract.available = false
    contract.reasons.push('native-incomplete')
  }
  const times = summary?.times ?? {}
  const batchWall = Object.entries(times).filter(([name]) => /^batch-\d+$/.test(name))
  const batchWallMs =
    batchWall.length && batchWall.every(([, value]) => ms(value) !== null)
      ? batchWall.reduce((sum, [, value]) => sum + value, 0)
      : null
  const batches = summary?.batches ?? []
  const suiteRunMs =
    batches.length && batches.every((batch) => ms(batch.suiteRunUs) !== null)
      ? batches.reduce((sum, batch) => sum + batch.suiteRunUs / 1000, 0)
      : null
  const outsideSuiteWallMs =
    batchWallMs !== null && suiteRunMs !== null && batchWallMs >= suiteRunMs
      ? batchWallMs - suiteRunMs
      : null
  const firstEvents = batches.map((batch) => ({
    label: batch.label ?? null,
    ms: ms(batch.launchToFirstEventMs),
  }))
  const manifestsAfter = nativeManifests(
    ctx.api,
    ctx.customBuild ||
      ['MIX_BUILD_PATH', 'MIX_BUILD_ROOT', 'MIX_TARGET'].some((name) => !!process.env[name]),
  )
  const plannedKeys =
    plan?.producers?.flatMap((producer) => producer.items?.map((item) => item.key) ?? []) ?? []
  if (plannedKeys.some((id) => !seen.has(id))) reasons.push('planned-identity-missing')
  return {
    schema: 1,
    runId: ctx.id,
    startedAt: ctx.startedAt,
    exit: summary?.exit ?? null,
    inventoryFiles: ctx.tests,
    binding: { version: ctx.version, head: ctx.head, workspace: ctx.workspace },
    input: ctx.input,
    environment: ctx.environment,
    nativeMode: ctx.nativeMode,
    cache: ctx.cache,
    measuredCache: summary?.cache?.mode ?? 'unknown',
    baseline: { manifests: ctx.manifests, discovery: ctx.discovery },
    afterBaseline: {
      manifests: manifestsAfter,
      head: after?.head ?? null,
      trust: 'read-only-unverified',
    },
    native: {
      complete: !reasons.length,
      reasons: unique(reasons),
      files,
      rows,
      counts,
      noStaleEvents:
        ctx.nativeMode === 'stale' &&
        !rows.length &&
        summary?.exit === 0 &&
        !!summary.batches?.length &&
        summary.batches.every((b) => b.empty === true && b.exit === 0),
      plannedMissingKeys: unique(plannedKeys.filter((id) => !seen.has(id))),
      durationWorkUs:
        Array.isArray(actual) &&
        actual.every((row) => Number.isFinite(row?.durationUs) && row.durationUs >= 0)
          ? actual.reduce((sum, row) => sum + row.durationUs, 0)
          : null,
    },
    contract,
    timings: {
      totalWallMs: ms(times.total),
      scanMs: ms(times.scan),
      toolSetupMs: ms(times.tools),
      planningMs: ms(times.plan),
      maintenanceWallMs: ms(times.maintain),
      discoveryMs: ms(times.discovery),
      cacheReadMs: ms(times.read),
      publishMs: ms(times.publish),
      batchWallMs,
      suiteRunMs,
      outsideSuiteWallMs,
      launchToFirstEvents: firstEvents,
      startupMs: null,
      executionOnlyMs: null,
      shadowScanMs: contract.available ? ms(shadow?.scanMs) : null,
      costReadMs: ctx.readOverheadMs + performance.now() - start,
      note: 'maintain includes read/discovery; batch wall includes startup; never sum nested phases or native durations as wall',
    },
    comparable: false,
    savingsMs: null,
    comparisonReasons: [
      'no-independent-same-input-native-candidate-pair',
      'equivalent-cache-initial-state-and-followup-cost-unproven',
    ],
    feedbackOnly: true,
    requiresFull: true,
  }
}

function compareFiles(ctx, files, shadow) {
  let contract = { available: false, reasons: ['missing-shadow'] }
  if (shadow) {
    const issues = []
    if (
      shadow.head !== ctx.head ||
      shadow.version !== ctx.version ||
      !ctx.head ||
      !ctx.version ||
      !['baseCommit', 'candidateCommit', 'workspaceDigest'].every(
        (k) => ctx.workspace?.[k] && shadow.workspace?.[k] === ctx.workspace[k],
      )
    )
      issues.push('shadow-binding-drift')
    for (const field of ['files', 'requiredFiles'])
      if (
        !Array.isArray(shadow[field]) ||
        shadow[field].some((file) => !pathOK(file)) ||
        new Set(shadow[field]).size !== shadow[field].length
      )
        issues.push(`invalid-shadow-${field}`)
    if (!issues.length) {
      const selected = unique(shadow.files),
        required = unique(shadow.requiredFiles)
      const unknown = unique([...selected, ...required].filter((file) => !ctx.tests.includes(file)))
      if (unknown.length) issues.push('unknown-shadow-files')
      contract = {
        available: !issues.length,
        reasons: issues,
        selectedFiles: selected,
        requiredFiles: required,
        unknown,
        missingRequiredInCandidate: required.filter((file) => !selected.includes(file)),
        missingRequiredInNative: required.filter((file) => !files.includes(file)),
        nativeOutsideCandidate: files.filter((file) => !selected.includes(file)),
        candidateNotExecuted: selected.filter((file) => !files.includes(file)),
        scanMs: ms(shadow.scanMs),
        identityCoverage: 'file-level-only-no-test-contract-proof',
      }
    } else contract = { available: false, reasons: issues }
  }
  return contract
}

// 离线核对只使用显式提供的收据，不按时间猜测父版本或改写原始记录。
/** 只用显式收据核对原生覆盖、预测范围和前次证据，不猜测父版本或改写历史。 */
export function reviewCost(report, shadow, previous) {
  const contract = report.native.complete
    ? compareFiles({ ...report.binding, tests: report.inventoryFiles }, report.native.files, shadow)
    : { available: false, reasons: ['native-incomplete'] }
  const match =
    !!previous &&
    previous.runId !== report.runId &&
    previous.native.complete &&
    previous.exit === 0 &&
    !!report.binding.version &&
    previous.binding.version === report.binding.version &&
    previous.afterBaseline.head === previous.binding.head &&
    !!previous.binding.head &&
    ['compile.elixir', 'compile.test_stale'].every((name) => {
      const before = report.baseline.manifests[name],
        prior = previous.afterBaseline.manifests[name]
      return (
        before?.state === 'present' &&
        prior?.state === 'present' &&
        !!before.sha256 &&
        before.sha256 === prior.sha256
      )
    })
  return {
    runId: report.runId,
    priorRunId: previous?.runId ?? null,
    priorManifestMatch: previous ? match : null,
    contract,
    feedbackOnly: true,
    requiresFull: true,
    comparable: false,
    savingsMs: null,
  }
}
