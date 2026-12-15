import { readFile } from 'node:fs/promises'
import path from 'node:path'

import { captureToolFingerprint, validateBundleReport } from '../../scripts/bundle-provenance.mjs'
import { coverageMetadata } from '../../scripts/generate-site.mjs'
import { usageReportMetadata } from '../../scripts/scan-usage.mjs'
import { captureSnapshot } from '../../scripts/snapshot.mjs'
import type { AuditData, CoverageReport, Report, RouteUsage, UsageReport } from '../src/spec'
import type { readSources } from './sources'

type BundleUpstream = { reportType: string; snapshotId: string; inputHash: string }

export async function readReports(
  root: string,
  sources: Awaited<ReturnType<typeof readSources>>,
): Promise<AuditData> {
  const directory = path.join(root, '.playwright/icons-refactor/current')
  let snapshot: ReturnType<typeof captureSnapshot> | undefined
  const currentSnapshot = () => (snapshot ??= captureSnapshot(root))

  async function checked<T>(
    filename: string,
    isCurrent: (value: T & { schemaVersion: number }) => boolean | Promise<boolean>,
  ): Promise<Report<T>> {
    try {
      const value = JSON.parse(await readFile(path.join(directory, filename), 'utf8'))
      return value.schemaVersion === 1 && (await isCurrent(value))
        ? { status: 'current', value }
        : { status: 'stale' }
    } catch (error) {
      return { status: (error as NodeJS.ErrnoException).code === 'ENOENT' ? 'missing' : 'stale' }
    }
  }
  const [usage, coverage] = await Promise.all([
    checked<UsageReport>(
      'usage-report.json',
      (value) => value.inputHash === usageReportMetadata(currentSnapshot()).inputHash,
    ),
    checked<CoverageReport>(
      'coverage-report.json',
      async (value) =>
        value.inputHash ===
        (await coverageMetadata(sources.selected, sources.coverage, currentSnapshot())).inputHash,
    ),
  ])
  const bundle = await checked<{
    snapshotId: string
    routes: RouteUsage[]
    upstream: BundleUpstream[]
  }>('bundle-report.json', async (value) => {
    if (
      value.snapshotId !== currentSnapshot().snapshotId ||
      !validateBundleReport(value, await captureToolFingerprint()) ||
      value.upstream.length !== 2
    ) {
      return false
    }
    return Object.entries({ usage, coverage }).every(
      ([reportType, report]) =>
        report.status === 'current' &&
        value.upstream.some(
          (input) =>
            input.reportType === reportType &&
            input.snapshotId === report.value.snapshotId &&
            input.inputHash === report.value.inputHash,
        ),
    )
  })
  return { usage, coverage, bundle }
}
