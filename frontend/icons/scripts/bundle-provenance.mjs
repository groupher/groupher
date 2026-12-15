import { readFile } from 'node:fs/promises'
import path from 'node:path'

import { contentHash, stableHash } from './snapshot.mjs'

export const bundleToolVersion = 'icons-bundle/2'

const toolInputs = [
  'bundle-build-plugin.ts',
  'bundle-browser.mjs',
  'bundle-compare.mjs',
  'bundle-evidence.mjs',
  'bundle-provenance.mjs',
  'bundle-routes.json',
  'bundle-ssr.mjs',
  'bundle-zero-reference.ts',
  'measure-bundle.mjs',
  'snapshot.mjs',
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
        !['usage', 'coverage'].includes(input.kind) ||
        input.snapshotId !== report.snapshotId ||
        !isHash(input.inputHash),
    ) ||
    new Set(report.upstream.map((input) => input.kind)).size !== report.upstream.length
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
