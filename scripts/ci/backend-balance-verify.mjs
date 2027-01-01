import { createHash } from 'node:crypto'
import { readFileSync, readdirSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

const hash = (value) => createHash('sha256').update(value).digest('hex')
const fail = (message) => {
  throw new Error(message)
}
const states = ['passed', 'skipped', 'excluded']
const reasons = new Set([
  'enabled',
  'unsupported-context',
  'discovery-failed',
  'baseline-invalid',
  'manifest-mismatch',
  'source-mismatch',
  'planning-failed',
])
const equal = (a, b) => JSON.stringify(a) === JSON.stringify(b)
const sorted = (values) => [...values].sort()
const unique = (values) => new Set(values).size === values.length
const pathOK = (value) =>
  typeof value === 'string' &&
  value.length > 0 &&
  !value.startsWith('/') &&
  !value.includes('\\') &&
  value.split('/').every((part) => part && part !== '.' && part !== '..')

/** 严格核对八片真实 formatter 报告；历史基线只提供独立文件与状态数量，不冒充同 SHA 身份 oracle。 */
export function verifyBalance(reports, baselineBytes, expected = {}) {
  const baseline = JSON.parse(baselineBytes)
  if (baseline.schema !== 1 || !Array.isArray(baseline.files) || !baseline.files.length)
    fail('invalid-baseline')
  const files = baseline.files.map((row) => row.file)
  if (!files.every(pathOK) || !unique(files) || !equal(files, sorted(files)))
    fail('invalid-baseline-files')
  const baselineByFile = new Map(baseline.files.map((row) => [row.file, row]))
  for (const row of baseline.files)
    for (const state of states)
      if (!Number.isSafeInteger(row[state]) || row[state] < 0) fail('invalid-baseline-count')
  if (!Array.isArray(reports) || reports.length !== 8) fail('missing-partitions')
  const ordered = [...reports].sort((a, b) => a.partition - b.partition)
  if (
    !equal(
      ordered.map((r) => r.partition),
      [1, 2, 3, 4, 5, 6, 7, 8],
    )
  )
    fail('invalid-partitions')
  const first = ordered[0]
  for (const key of ['run', 'attempt', 'commit']) {
    if (
      typeof first[key] !== 'string' ||
      !first[key] ||
      ordered.some((r) => r[key] !== first[key]) ||
      (expected[key] && expected[key] !== first[key])
    )
      fail('inconsistent-' + key)
  }
  if (
    !['balanced', 'native-fallback'].includes(first.mode) ||
    ordered.some((r) => r.mode !== first.mode)
  )
    fail('mixed-mode')
  const baselineHash = hash(baselineBytes)
  for (const r of ordered) {
    if (
      r.schema !== 1 ||
      r.baselineHash !== baselineHash ||
      r.suiteFinished !== true ||
      r.exit !== 0 ||
      r.outcome !== 'success'
    )
      fail('incomplete-execution')
    if (
      !reasons.has(r.reason) ||
      (r.mode === 'balanced' && r.reason !== 'enabled') ||
      (r.mode === 'native-fallback' && r.reason === 'enabled')
    )
      fail('invalid-reason')
  }
  if (first.mode === 'balanced') {
    const plan = ordered.map((r) => r.assigned)
    const manifest = first.manifest
    if (!Array.isArray(manifest) || !equal(manifest, files)) fail('baseline-discovery-drift')
    const discoveryHash = hash(JSON.stringify(manifest))
    for (const r of ordered) {
      if (
        !equal(r.manifest, manifest) ||
        r.discoveryHash !== discoveryHash ||
        !Array.isArray(r.assigned) ||
        !r.assigned.length ||
        !equal(r.assigned, sorted(r.assigned)) ||
        !r.assigned.every(pathOK)
      )
        fail('invalid-plan')
    }
    const assigned = plan.flat()
    if (!unique(assigned) || !equal(sorted(assigned), files)) fail('incomplete-plan')
    const planHash = hash(JSON.stringify(plan))
    if (ordered.some((r) => r.planHash !== planHash)) fail('plan-hash-drift')
  } else {
    for (const key of ['discoveryHash', 'planHash'])
      if (ordered.some((r) => (r[key] ?? null) !== (first[key] ?? null)))
        fail('fallback-hash-drift')
  }
  const identities = new Set()
  const seenFiles = new Set()
  const totals = Object.fromEntries(states.map((state) => [state, 0]))
  for (const r of ordered) {
    if (!Array.isArray(r.actual) || !r.actual.length) fail('empty-actual')
    const actualFiles = r.actual.map((row) => row.file)
    if (first.mode === 'balanced' && !equal(sorted(actualFiles), r.assigned))
      fail('actual-assignment-drift')
    for (const row of r.actual) {
      if (
        !baselineByFile.has(row.file) ||
        seenFiles.has(row.file) ||
        !Array.isArray(row.tests) ||
        !row.tests.length
      )
        fail('invalid-actual-file')
      seenFiles.add(row.file)
      const counts = Object.fromEntries(states.map((state) => [state, 0]))
      for (const test of row.tests) {
        if (
          typeof test.module !== 'string' ||
          !test.module ||
          typeof test.name !== 'string' ||
          !test.name ||
          !states.includes(test.status)
        )
          fail('invalid-test-identity')
        const key = JSON.stringify([row.file, test.module, test.name])
        if (identities.has(key)) fail('duplicate-test-identity')
        identities.add(key)
        counts[test.status]++
      }
      for (const state of states) {
        if (row[state] !== counts[state] || row[state] !== baselineByFile.get(row.file)[state])
          fail('baseline-status-drift')
        totals[state] += row[state]
      }
    }
  }
  if (!equal(sorted([...seenFiles]), files)) fail('missing-actual-file')
  return {
    schema: 1,
    ...Object.fromEntries(['run', 'attempt', 'commit', 'mode'].map((k) => [k, first[k]])),
    baselineHash,
    discoveryHash: first.discoveryHash ?? null,
    planHash: first.planHash ?? null,
    partitions: 8,
    files: seenFiles.size,
    tests: identities.size,
    ...totals,
    complete: true,
    scope:
      'actual-native-identities-and-R26-file-status-counts; no-independent-same-SHA-native-identity-oracle',
  }
}

function findReports(directory) {
  return readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const path = join(directory, entry.name)
    if (entry.isDirectory()) return findReports(path)
    return entry.isFile() && entry.name === 'backend-balance-report.json'
      ? [JSON.parse(readFileSync(path, 'utf8'))]
      : []
  })
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  const directory = process.argv[2]
  let result
  try {
    result = verifyBalance(
      findReports(directory),
      readFileSync(process.argv[3] ?? 'scripts/ci/backend-balance-baseline.json'),
      {
        run: process.env.GITHUB_RUN_ID,
        attempt: process.env.GITHUB_RUN_ATTEMPT,
        commit: process.env.GITHUB_SHA,
      },
    )
  } catch (error) {
    result = { schema: 1, complete: false, error: error.message }
    process.exitCode = 1
  }
  if (directory)
    writeFileSync(join(directory, 'backend-balance-comparison.json'), JSON.stringify(result) + '\n')
  console.log(JSON.stringify(result))
}
