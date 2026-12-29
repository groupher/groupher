import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { test } from 'node:test'

import { readReports } from '../app/server/reports.ts'
import {
  bundleReportInputHash,
  bundleRouteInputHash,
  bundleToolVersion,
  captureToolFingerprint,
} from './bundle-provenance.mjs'
import { coverageMetadata } from './generate-site.mjs'
import { usageReportMetadata } from './scan-usage.mjs'
import { captureSnapshot, stableHash } from './snapshot.mjs'

async function bundleFixture(snapshot, upstream) {
  const header = {
    toolVersion: bundleToolVersion,
    snapshotId: snapshot.snapshotId,
    commit: snapshot.commit,
    upstream,
  }
  const conditions = { host: 'landing', route: '/' }
  const route = {
    ...header,
    id: 'landing-home',
    host: 'landing',
    path: '/',
    inputs: { zero: null },
    conditions,
    comparisonHash: stableHash(conditions),
  }
  const report = {
    ...header,
    schemaVersion: 1,
    toolFingerprint: await captureToolFingerprint(),
    builds: { landing: { hashes: { clientGraph: stableHash('client-graph') } } },
    routes: [route],
  }
  route.inputHash = bundleRouteInputHash(report, route)
  return { ...report, inputHash: bundleReportInputHash(report) }
}

test('gallery verifies three independent reports against one checkout snapshot', async (t) => {
  const fixture = mkdtempSync(path.join(os.tmpdir(), 'gallery-audit-'))
  t.after(() => rmSync(fixture, { recursive: true, force: true }))
  const root = path.join(fixture, 'repo')
  mkdirSync(root)
  const git = (...args) => execFileSync('git', args, { cwd: root, stdio: 'ignore' })
  const write = (name, data) => {
    const file = path.join(root, name)
    mkdirSync(path.dirname(file), { recursive: true })
    writeFileSync(file, data)
  }
  const source = 'frontend/core/example.ts'
  const catalog = 'frontend/icons/site/catalog.json'
  const reports = '.playwright/icons-refactor/current'
  const sources = { selected: 'phosphor', coverage: {} }
  const storeReport = (name, report) =>
    write(`${reports}/${name}-report.json`, JSON.stringify(report))

  git('init')
  git('config', 'user.name', 'Test')
  git('config', 'user.email', 'test@example.com')
  write(source, 'export const value = 1\n')
  write(catalog, '{}\n')
  git('add', '.')
  git('commit', '-m', 'fixture')

  async function assertStatuses(expected, snapshots) {
    const traceFile = path.join(fixture, 'git-trace.log')
    writeFileSync(traceFile, '')
    const previousTrace = process.env.GIT_TRACE
    process.env.GIT_TRACE = traceFile
    try {
      const result = await readReports(root, sources)
      assert.deepEqual(
        Object.values(result).map(({ status }) => status),
        expected,
      )
    } finally {
      if (previousTrace === undefined) delete process.env.GIT_TRACE
      else process.env.GIT_TRACE = previousTrace
    }
    const trace = readFileSync(traceFile, 'utf8')
    assert.equal((trace.match(/built-in: git ls-files/g) ?? []).length, snapshots)
  }

  await assertStatuses(['missing', 'missing', 'missing'], 0)
  const snapshot = captureSnapshot(root)
  const usage = usageReportMetadata(snapshot)
  const coverage = await coverageMetadata(sources.selected, sources.coverage, snapshot)
  const upstream = Object.entries({ usage, coverage }).map(([reportType, report]) => ({
    reportType,
    snapshotId: report.snapshotId,
    inputHash: report.inputHash,
  }))
  const bundle = await bundleFixture(snapshot, upstream)
  storeReport('usage', usage)
  storeReport('coverage', coverage)
  storeReport('bundle', bundle)
  await assertStatuses(['current', 'current', 'current'], 1)

  // Recompute the Bundle's own hashes so the dependency mismatch is the only failure.
  const wrongUsage = { ...upstream[0], inputHash: stableHash('another usage report') }
  storeReport('bundle', await bundleFixture(snapshot, [wrongUsage, upstream[1]]))
  await assertStatuses(['current', 'current', 'stale'], 1)
  storeReport('bundle', await bundleFixture(snapshot, [upstream[0]]))
  await assertStatuses(['current', 'current', 'stale'], 1)
  storeReport('bundle', await bundleFixture(snapshot, []))
  await assertStatuses(['current', 'current', 'stale'], 1)
  storeReport('bundle', bundle)
  rmSync(path.join(root, reports, 'coverage-report.json'))
  await assertStatuses(['current', 'missing', 'stale'], 1)
  storeReport('coverage', { ...coverage, snapshotId: stableHash('another coverage snapshot') })
  await assertStatuses(['current', 'current', 'stale'], 1)
  storeReport('coverage', coverage)

  storeReport('bundle', { ...bundle, toolFingerprint: stableHash('other tool') })
  await assertStatuses(['current', 'current', 'stale'], 1)
  storeReport('bundle', bundle)
  write(source, 'export const value = 2\n')
  await assertStatuses(['stale', 'current', 'stale'], 1)
  write(catalog, '{"changed":true}\n')
  await assertStatuses(['stale', 'stale', 'stale'], 1)
})
