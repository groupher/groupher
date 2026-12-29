import { readFile } from 'node:fs/promises'
import path from 'node:path'

import { coverageMetadata } from './generate-site.mjs'
import { usageReportMetadata } from './scan-usage.mjs'
import { contentHash, sourceSnapshotId, stableHash } from './snapshot.mjs'

export const bundleToolVersion = 'icons-bundle/2'

const toolInputs = [
  'bundle-artifact-profiles.json',
  'bundle-build.mjs',
  'bundle-build-plugin.ts',
  'bundle-browser.mjs',
  'bundle-compare.mjs',
  'bundle-evidence.mjs',
  'bundle-distribution.mjs',
  'bundle-provenance.mjs',
  'bundle-routes.json',
  'bundle-ssr.mjs',
  'check-import.mjs',
  'generate-native.mjs',
  'generate-site.mjs',
  'logo-svg.mjs',
  'measure-bundle.mjs',
  'react-icons.mjs',
  'react-icons-vite.mjs',
  'scan-usage.mjs',
  'snapshot.mjs',
  'usage-ast.mjs',
  'usage-assets.mjs',
  'usage-resolve.mjs',
  'usage-styles.mjs',
]

export async function captureToolFingerprint() {
  return stableHash(
    await Promise.all(
      toolInputs.map(async (file) => [
        file,
        contentHash(await readFile(path.join(import.meta.dirname, file))),
      ]),
    ),
  )
}

export function checkBuildSnapshots(snapshot, zeroSnapshot) {
  if (snapshot.snapshotId !== sourceSnapshotId(snapshot.files)) {
    throw new Error('Source snapshot manifest does not match the recorded snapshot ID')
  }
  if (
    zeroSnapshot &&
    (zeroSnapshot.snapshotId !== snapshot.snapshotId ||
      sourceSnapshotId(Object.entries(zeroSnapshot.files)) !== snapshot.snapshotId)
  ) {
    throw new Error('Zero-reference graph inputs differ from the measured build snapshot')
  }
}

export async function checkBundleUpstream(snapshot, { usage, coverage }) {
  const inputs = []
  for (const [reportType, report] of Object.entries({ usage, coverage })) {
    if (!report) continue
    const expected =
      reportType === 'usage'
        ? usageReportMetadata(snapshot)
        : await coverageMetadata(report.selected, report.providers, snapshot)
    if (
      report.schemaVersion !== expected.schemaVersion ||
      report.toolVersion !== expected.toolVersion ||
      report.snapshotId !== expected.snapshotId ||
      report.inputHash !== expected.inputHash
    ) {
      throw new Error(`The ${reportType} report does not match this snapshot and the current tools`)
    }
    inputs.push({ reportType, snapshotId: expected.snapshotId, inputHash: expected.inputHash })
  }
  return inputs
}

const isHash = (value) => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value)

export function bundleRouteInputHash(report, route) {
  return stableHash({
    snapshotId: report.snapshotId,
    toolFingerprint: report.toolFingerprint,
    upstream: report.upstream,
    id: route.id,
    host: route.host,
    path: route.path,
    conditions: route.conditions,
    build: report.builds[route.host]?.hashes,
    inputs: route.inputs,
  })
}

export function bundleReportInputHash({
  toolVersion,
  toolFingerprint,
  snapshotId,
  upstream,
  builds,
  routes,
}) {
  return stableHash({ toolVersion, toolFingerprint, snapshotId, upstream, builds, routes })
}

export function validateBundleReport(report, toolFingerprint) {
  if (
    report?.schemaVersion !== 1 ||
    report.toolVersion !== bundleToolVersion ||
    !isHash(toolFingerprint) ||
    report.toolFingerprint !== toolFingerprint ||
    !isHash(report.snapshotId) ||
    !Array.isArray(report.routes) ||
    !Array.isArray(report.upstream) ||
    !report.builds ||
    report.routes.length === 0
  )
    return false
  if (
    report.upstream.some(
      (input) =>
        !['usage', 'coverage'].includes(input.reportType) ||
        input.snapshotId !== report.snapshotId ||
        !isHash(input.inputHash),
    ) ||
    new Set(report.upstream.map((input) => input.reportType)).size !== report.upstream.length
  )
    return false
  const ids = new Set()
  for (const route of report.routes) {
    if (
      typeof route.id !== 'string' ||
      ids.has(route.id) ||
      route.snapshotId !== report.snapshotId ||
      route.toolVersion !== report.toolVersion ||
      route.commit !== report.commit ||
      !Array.isArray(route.upstream) ||
      stableHash(route.upstream) !== stableHash(report.upstream) ||
      !route.inputs ||
      (route.inputs.zero !== null && !isHash(route.inputs.zero)) ||
      !isHash(report.builds[route.host]?.hashes?.clientGraph) ||
      route.conditions?.host !== route.host ||
      route.conditions?.route !== route.path ||
      route.comparisonHash !== stableHash(route.conditions) ||
      route.inputHash !== bundleRouteInputHash(report, route)
    )
      return false
    ids.add(route.id)
  }
  return report.inputHash === bundleReportInputHash(report)
}
