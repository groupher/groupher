import { digest } from '../verification/plan.mjs'
import { key } from './archive.mjs'

const domains = ['monitor', 'messaging', 'interactions']
const methodPrefixes = {
  monitor: ['GroupherServer.Monitor.Findings.ApiQuery.'],
  messaging: [
    'GroupherServer.Messaging.DeliveryWindow.',
    'GroupherServer.Messaging.DeliverySchedule.',
    'GroupherServer.Messaging.DeliveryAttempt.',
  ],
  interactions: [
    'GroupherServer.CMS.Interactions.Projection.Query.',
    'GroupherServer.CMS.Interactions.Projection.AsyncRead.',
    'GroupherServer.CMS.Interactions.DefaultViewerState.',
  ],
}
const sorted = (values) => [...new Set(values)].sort()
const ms = (value) => (Number.isFinite(value) && value >= 0 ? value : null)
const safePath = (file) =>
  typeof file === 'string' &&
  file.length > 0 &&
  !file.startsWith('/') &&
  !file.includes('\\') &&
  file.split('/').every((part) => part && part !== '..' && part !== '.')
const equal = (a, b) => digest(a) === digest(b)

/** 逐项核对事前预测、事后采集和实际覆盖，区分完整性与被阻止的长期授权。 */
export function reconcileShadow({ report, shadow, shadowDigest, plan, audit, summary } = {}) {
  const issues = [],
    results = {},
    hitIds = new Map(domains.map((d) => [d, new Set()]))
  let probeSetupUs = 0,
    probeFinalizeUs = 0,
    probesComplete = false
  let collectionChecked = false
  let missingPlanKeys = [],
    extraNativeKeys = []
  try {
    if (!report || !shadow || !summary) throw new Error('missing-input')
    if (!shadowDigest || digest(shadow) !== shadowDigest) issues.push('shadow-digest-drift')
    if (shadow.feedbackOnly !== true || shadow.requiresFull !== true)
      issues.push('shadow-execution-contract')
    if (!report.runId || shadow.runId !== report.runId || summary.id !== report.runId)
      issues.push('run-binding-drift')
    for (const name of ['head', 'version'])
      if (!report.binding?.[name] || report.binding[name] !== shadow[name])
        issues.push(`binding:${name}`)
    for (const name of ['baseCommit', 'candidateCommit', 'workspaceDigest'])
      if (
        !report.binding?.workspace?.[name] ||
        report.binding.workspace[name] !== shadow.workspace?.[name]
      )
        issues.push(`workspace:${name}`)
    for (const name of ['files', 'requiredFiles', 'directFiles']) {
      if (
        !Array.isArray(shadow[name]) ||
        shadow[name].some((file) => !safePath(file)) ||
        new Set(shadow[name]).size !== shadow[name].length
      )
        throw new Error(`invalid-shadow:${name}`)
    }
    if (!Array.isArray(shadow.unknown) || shadow.unknown.length) issues.push('shadow-unknown')
    if (!Array.isArray(report.inventoryFiles) || !report.inventoryFiles.length)
      issues.push('missing-inventory')
    const inventory = new Set(report.inventoryFiles ?? [])
    if (
      [...shadow.files, ...shadow.requiredFiles, ...shadow.directFiles].some(
        (file) => !inventory.has(file),
      )
    )
      issues.push('shadow-unknown-file')
    const selectedFiles = new Set(shadow.files)
    const requiredMissing = shadow.requiredFiles.filter((file) => !selectedFiles.has(file))
    const directMissing = shadow.directFiles.filter((file) => !selectedFiles.has(file))
    if (requiredMissing.length) issues.push('missing-required-candidate')
    if (directMissing.length) issues.push('missing-direct-candidate')
    const rows = new Map()
    if (!Array.isArray(report.native?.rows)) throw new Error('missing-native-identities')
    for (const row of report.native.rows) {
      if (
        !row ||
        !safePath(row.file) ||
        !['module', 'name'].every((name) => typeof row[name] === 'string' && row[name]) ||
        row.params != null ||
        !['passed', 'failed', 'excluded', 'skipped'].includes(row.status)
      )
        throw new Error('invalid-native-identity')
      const id = key(row)
      if (rows.has(id)) issues.push('duplicate-native-identity')
      rows.set(id, row)
    }
    const actualFiles = sorted([...rows.values()].map((row) => row.file))
    const actualFileSet = new Set(actualFiles)
    if (!equal(actualFiles, sorted(report.native.files ?? [])))
      issues.push('native-file-identity-drift')
    if (report.native.complete !== true || (report.native.plannedMissingKeys ?? []).length)
      issues.push('native-incomplete')
    if (
      ![0, 2].includes(summary.exit) ||
      report.exit !== summary.exit ||
      (summary.exit === 0 && [...rows.values()].some((row) => row.status === 'failed')) ||
      (summary.exit === 2 && ![...rows.values()].some((row) => row.status === 'failed'))
    )
      issues.push('native-status-exit-drift')
    if (summary.issues?.length) issues.push('native-summary-issues')
    if (report.nativeMode !== 'full') issues.push('stale-partial-not-full-control')
    else {
      if (!plan || plan.scope !== 'full') issues.push('missing-full-plan')
      else {
        for (const name of ['baseCommit', 'candidateCommit', 'workspaceDigest'])
          if (plan[name] !== report.binding.workspace[name]) issues.push(`plan-workspace:${name}`)
        const { planDigest, ...body } = plan
        if (!planDigest || digest(body) !== planDigest || summary.planDigest !== planDigest)
          issues.push('plan-digest-drift')
        const expected = plan.producers.flatMap((producer) =>
          producer.items.map((item) => item.key),
        )
        if (new Set(expected).size !== expected.length) issues.push('duplicate-plan-identity')
        missingPlanKeys = expected.filter((id) => !rows.has(id))
        const expectedSet = new Set(expected)
        extraNativeKeys = [...rows.keys()].filter((id) => !expectedSet.has(id))
        if (missingPlanKeys.length || extraNativeKeys.length)
          issues.push('full-plan-identity-drift')
      }
      if (shadow.requiredFiles.some((file) => !actualFileSet.has(file)))
        issues.push('missing-required-native')
    }
    // 日常 stale 没有探针，只核对已有原生事件，不能推断其他身份。
    if (report.nativeMode === 'stale' && audit == null) {
      collectionChecked = true
    } else {
      const context = audit?.context
      if (audit?.complete !== true || audit.reason) issues.push('audit-incomplete')
      if (
        !context ||
        context.allDomains !== true ||
        context.id !== report.runId ||
        context.version !== shadow.version ||
        context.head !== shadow.head ||
        context.commit !== shadow.workspace.candidateCommit ||
        context.workspace !== shadow.workspace.workspaceDigest ||
        context.shadowDigest !== shadowDigest ||
        context.plan !== plan?.planDigest
      )
        issues.push('audit-binding-drift')
      if (!Array.isArray(audit?.batches) || !audit.batches.length)
        throw new Error('missing-audit-batches')
      probesComplete = true
      if (!Array.isArray(summary.batches) || summary.batches.length !== audit.batches.length)
        throw new Error('batch-count-mismatch')
      const expectedBatches = new Map()
      for (const batch of summary.batches) {
        if (!batch.label || expectedBatches.has(batch.label))
          throw new Error('duplicate-summary-batch')
        expectedBatches.set(batch.label, batch)
      }
      const batchLabels = new Set()
      let total = 0
      for (const batch of audit.batches) {
        if (!batch.label || batchLabels.has(batch.label)) issues.push('duplicate-or-missing-batch')
        batchLabels.add(batch.label)
        const expectedBatch = expectedBatches.get(batch.label)
        if (
          !expectedBatch ||
          !expectedBatch.auditBinding ||
          expectedBatch.auditBinding !== batch.binding ||
          !expectedBatch.identityDigest ||
          expectedBatch.identityDigest !== batch.identityDigest ||
          expectedBatch.tests !== batch.total
        )
          issues.push('batch-binding-or-identity-drift')
        if (
          !Array.isArray(batch.hits) ||
          !Array.isArray(batch.domains?.monitor?.hits) ||
          !equal(batch.hits, batch.domains.monitor.hits)
        )
          issues.push('monitor-hits-drift')
        if (batch.asyncCalls != null && batch.asyncCalls !== 0) issues.push('async-attribution-gap')
        if (
          batch.issue ||
          !batch.binding ||
          !batch.reportDigest ||
          !Number.isSafeInteger(batch.total) ||
          batch.total < 0
        )
          issues.push('invalid-audit-batch')
        if (!Array.isArray(batch.hits)) issues.push('missing-audit-hits')
        total += Number.isSafeInteger(batch.total) ? batch.total : 0
        if (
          ![batch.setupUs, batch.finalizeUs].every(
            (value) => Number.isSafeInteger(value) && value >= 0,
          )
        )
          probesComplete = false
        else {
          probeSetupUs += batch.setupUs
          probeFinalizeUs += batch.finalizeUs
        }
        for (const domain of domains) {
          const entry = batch.domains?.[domain]
          if (!entry || !Array.isArray(entry.hits)) {
            issues.push(`missing-domain:${domain}`)
            continue
          }
          if (
            entry.issue ||
            (entry.asyncCalls != null && entry.asyncCalls !== 0) ||
            entry.complete === false ||
            ['dropped', 'ambiguous', 'unattributed', 'observedAsyncCalls'].some(
              (field) => entry[field] != null && entry[field] !== 0,
            ) ||
            (entry.unknown != null && (!Array.isArray(entry.unknown) || entry.unknown.length))
          )
            issues.push(`domain-incomplete:${domain}`)
          for (const hit of entry.hits) {
            const row = rows.get(hit.id)
            if (
              !row ||
              row.file !== hit.file ||
              row.status !== 'passed' ||
              !Array.isArray(hit.methods) ||
              !hit.methods.length ||
              hit.methods.some(
                (method) =>
                  typeof method !== 'string' ||
                  !/\.[a-zA-Z_][a-zA-Z0-9_!?]*\/\d+$/.test(method) ||
                  !methodPrefixes[domain].some((prefix) => method.startsWith(prefix)),
              )
            ) {
              issues.push(`invalid-hit:${domain}`)
              continue
            }
            if (hitIds.get(domain).has(hit.id)) issues.push(`duplicate-hit:${domain}`)
            hitIds.get(domain).add(hit.id)
          }
        }
      }
      if (
        audit.batches.length === 1 &&
        audit.batches[0].identityDigest !== digest([...rows.keys()].sort())
      )
        issues.push('single-batch-identity-drift')
      if (total !== report.native.rows.length) issues.push('audit-native-count-drift')
      if (!probesComplete) issues.push('probe-timing-missing')
      collectionChecked = true
      for (const domain of domains) {
        const ids = sorted(hitIds.get(domain)),
          files = sorted(ids.map((id) => rows.get(id).file))
        const missedFiles = files.filter((file) => !selectedFiles.has(file))
        if (missedFiles.length) issues.push(`missed-dynamic:${domain}`)
        const candidate = shadow.domains?.[domain]
        const covered = Array.isArray(candidate?.files) ? new Set(candidate.files) : null
        const raw = Array.isArray(candidate?.rawFiles) ? new Set(candidate.rawFiles) : null
        if (!covered || !raw) issues.push('missing-static-domain:' + domain)
        if (
          candidate?.unknown != null &&
          (!Array.isArray(candidate.unknown) || candidate.unknown.length)
        )
          issues.push('static-domain-unknown:' + domain)
        const domainMisses = covered ? files.filter((f) => !covered.has(f)) : null
        if (domainMisses?.length && !missedFiles.length) issues.push('missed-domain:' + domain)
        results[domain] = {
          hitKeys: ids,
          hitFiles: files,
          missedFiles,
          outsideDomainFiles: domainMisses,
          outsideRawFiles: raw ? files.filter((f) => !raw.has(f)) : null,
          observedOnly:
            report.nativeMode !== 'full' ||
            audit.complete !== true ||
            audit.batches.some((b) => b.issue || !b.domains?.[domain]),
        }
      }
    }
  } catch (error) {
    probesComplete = false
    issues.push(`invalid-evidence:${error.message}`)
  }
  const uniqueIssues = sorted(issues)
  const states = explainStates({ report, shadow, issues: uniqueIssues, collectionChecked, results })
  return {
    complete:
      !uniqueIssues.length &&
      states.collection.status === 'complete' &&
      states.prediction.status === 'matched-observed',
    issues: uniqueIssues,
    states,
    domains: results,
    missingPlanKeys,
    extraNativeKeys,
    timings: {
      shadowWallMs: ms(summary?.times?.shadow),
      shadowScanMs: ms(shadow?.scanMs),
      nativeScanMs: ms(report?.timings?.scanMs),
      maintenanceWallMs: ms(report?.timings?.maintenanceWallMs),
      planningMs: ms(report?.timings?.planningMs),
      collectionSetupMs: probesComplete ? probeSetupUs / 1000 : null,
      collectionFinalizeMs: probesComplete ? probeFinalizeUs / 1000 : null,
      batchWallMs: ms(report?.timings?.batchWallMs),
      suiteRunMs: ms(report?.timings?.suiteRunMs),
      totalWallMs: ms(summary?.times?.total),
      note: 'shadow wall includes scan; maintenance may include discovery; probes are partial instrumentation cost, not net overhead',
    },
    comparison: 'unpaired-net-and-extra-overhead-unknown',
    extraOverheadMs: null,
    savingsMs: null,
    feedbackOnly: true,
    requiresFull: true,
  }
}

// 状态只解释本次证据，不能通过静态 unknown 或局部命中倒签长期授权。
function explainStates({ report, shadow, issues, collectionChecked, results }) {
  const predictionOnly = (issue) =>
    issue === 'shadow-unknown' ||
    issue === 'shadow-unknown-file' ||
    issue === 'stale-partial-not-full-control' ||
    issue.startsWith('missing-required-') ||
    issue === 'missing-direct-candidate' ||
    issue.startsWith('missed-') ||
    issue.startsWith('missing-static-domain:') ||
    issue.startsWith('static-domain-unknown:')
  const collectionIssues = issues.filter((issue) => !predictionOnly(issue))
  const partial = report?.nativeMode !== 'full'
  const collectionStatus = !collectionChecked
    ? 'unavailable'
    : collectionIssues.length
      ? 'incomplete'
      : partial
        ? 'partial'
        : 'complete'
  const unknown = []
  const add = (source, reason) =>
    unknown.push({ source, reason: typeof reason === 'string' ? reason : 'invalid-unknown-item' })
  if (Array.isArray(shadow?.unknown))
    for (const reason of shadow.unknown) add('shadow.unknown', reason)
  else add('shadow.unknown', 'missing-or-invalid-unknown-list')
  for (const domain of domains) {
    const entry = shadow?.domains?.[domain]
    if (!entry || !Array.isArray(entry.files) || !Array.isArray(entry.rawFiles))
      add('shadow.domains.' + domain, 'missing-static-domain')
    if (entry?.unknown != null) {
      if (Array.isArray(entry.unknown))
        for (const reason of entry.unknown) add('shadow.domains.' + domain + '.unknown', reason)
      else add('shadow.domains.' + domain + '.unknown', 'invalid-unknown-list')
    }
  }
  const counts = { passed: 0, failed: 0, skipped: 0, excluded: 0 }
  for (const row of Array.isArray(report?.native?.rows) ? report.native.rows : []) {
    if (row && Object.hasOwn(counts, row.status)) counts[row.status]++
  }
  for (const status of ['failed', 'skipped', 'excluded'])
    if (counts[status]) add('native.rows', status + ':' + counts[status])
  if (partial) add('nativeMode', 'only-executed-partial-scope')
  if (collectionStatus !== 'complete') add('collection', 'collection-' + collectionStatus)
  for (const issue of issues)
    if (!unknown.some((item) => item.reason === issue)) add('reconciliation', issue)
  const mismatches = issues.filter(
    (issue) =>
      issue.startsWith('missed-') ||
      issue.startsWith('missing-required-') ||
      issue === 'missing-direct-candidate',
  )
  for (const item of unknown) {
    item.disposition = 'unresolved'
    const scoped =
      /^(monitor|messaging|interactions):(runtime-dispatch-unobserved|contract-completeness-unproven)$/.exec(
        item.reason,
      )
    const domainSource = /^shadow\.domains\.(monitor|messaging|interactions)\.unknown$/.exec(
      item.source,
    )
    const domain = scoped?.[1] ?? domainSource?.[1]
    const kind = scoped?.[2] ?? (domainSource ? item.reason : null)
    if (domain && kind === 'contract-completeness-unproven') {
      item.disposition = 'unproven-contract'
      item.scope = 'long-term-contract-remains-unproven'
    } else if (
      domain &&
      kind === 'runtime-dispatch-unobserved' &&
      collectionStatus === 'complete' &&
      results?.[domain]?.hitKeys.length &&
      !results[domain].observedOnly
    ) {
      item.disposition = 'observed-this-run'
      item.scope = 'only-confirmed-direct-identities-this-run-not-future-dispatch'
      item.evidence = { domain, files: results[domain].hitFiles, keys: results[domain].hitKeys }
    } else if (
      item.source === 'reconciliation' &&
      (item.reason === 'shadow-unknown' || item.reason.startsWith('static-domain-unknown:'))
    ) {
      item.disposition = 'summary-see-original-items'
    }
  }
  const blockers = unknown.filter((item) => item.disposition === 'unresolved')
  const coveredDomains = domains.filter(
    (domain) =>
      collectionStatus === 'complete' &&
      results?.[domain]?.hitKeys.length &&
      !results[domain].observedOnly,
  )
  const predictionStatus = !collectionChecked
    ? 'unavailable'
    : mismatches.length
      ? 'mismatch'
      : blockers.length
        ? 'unknown'
        : 'matched-observed'
  return {
    collection: {
      status: collectionStatus,
      issues: collectionIssues,
      counts,
      scope: partial ? 'executed-only' : 'full-native',
    },
    prediction: {
      status: predictionStatus,
      scope: 'this-run-executed-identities-only',
      issues: mismatches,
      unknown,
      observedScope: {
        status: predictionStatus,
        coveredDomains,
        uncoveredDomains: domains.filter((domain) => !coveredDomains.includes(domain)),
        blockers,
      },
      contractsComplete: false,
      exclusionAuthorized: false,
    },
    policy: {
      status: 'blocked',
      level: 'none',
      reasons: [
        'positive-evidence-is-not-exclusion-permission',
        'long-term-contracts-and-independent-cross-version-evidence-unproven',
      ],
      feedbackOnly: true,
      requiresFull: true,
    },
  }
}
