import { execFile } from 'node:child_process'
import { readFile } from 'node:fs/promises'
import path from 'node:path'
import { promisify } from 'node:util'

import { captureToolFingerprint, validateBundleReport } from '../../scripts/bundle-provenance.mjs'
import { coverageMetadata } from '../../scripts/generate-site.mjs'
import { captureSnapshot } from '../../scripts/snapshot.mjs'
import type { AuditData, Report } from '../src/spec'
import type { readSources } from './sources'

const run = promisify(execFile)

export async function readReports(
  root: string,
  sources: Awaited<ReturnType<typeof readSources>>,
): Promise<AuditData> {
  const directory = path.join(root, '.playwright/icons-refactor/current')
  const usagePath = path.join(directory, 'usage-report.json')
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
  return {
    usage: await checked('usage-report.json', async () => {
      await run(process.execPath, ['frontend/icons/scripts/scan-usage.mjs', '--check', usagePath], {
        cwd: root,
        timeout: 10000,
      })
      return true
    }),
    coverage: await checked(
      'coverage-report.json',
      async (value) =>
        value.inputHash === (await coverageMetadata(sources.selected, sources.coverage)).inputHash,
    ),
    bundle: await checked(
      'bundle-report.json',
      async (value) =>
        value.snapshotId === captureSnapshot(root).snapshotId &&
        validateBundleReport(value, await captureToolFingerprint()),
    ),
  }
}
