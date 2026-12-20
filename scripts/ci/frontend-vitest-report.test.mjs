import assert from 'node:assert/strict'
import { test } from 'node:test'

import { affectedFiles, balance, compare } from './frontend-vitest-report.mjs'

const files = ['frontend/dash/a.test.ts', 'frontend/community/b.test.ts', 'frontend/core/c.test.ts']

test('allocates slow files first and covers every file once', () => {
  const { shards, fallbackMs } = balance(files, { [files[0]]: 10, [files[1]]: 4 }, 2)
  assert.equal(fallbackMs, 10)
  assert.deepEqual(shards.flatMap((shard) => shard.files).sort(), [...files].sort())
  assert.deepEqual(
    shards.map((shard) => shard.estimatedMs),
    [14, 10],
  )
})

test('uses native and workspace affected files with conservative shared fallback', () => {
  assert.deepEqual(
    affectedFiles(files, [files[2]], ['frontend/dash/scoped.ts'], true).files,
    [files[2], files[0]].sort(),
  )
  assert.deepEqual(affectedFiles(files, [], ['frontend/core/shared.ts'], true).files, files)
  assert.deepEqual(affectedFiles(files, [], ['pnpm-lock.yaml'], true).files, files)
  assert.deepEqual(affectedFiles(files, [], ['docs/readme.md'], true).files, [])
  assert.deepEqual(affectedFiles(files, [], [], false).files, files)
})

test('reports missing and repeated shard files and affected failure misses', () => {
  const full = {
    results: files.map((file, i) => ({ file, status: i === 1 ? 'failed' : 'passed' })),
  }
  const plan = {
    files,
    affected: { files: [files[0]] },
    timings: {},
    partitions: { 4: { fallbackMs: 1 } },
  }
  const records = [{ results: [full.results[0], full.results[0]], durationMs: 1 }]
  const result = compare(plan, full, { 4: records, 8: records })
  assert.deepEqual(result.missedFailures, [files[1]])
  assert.deepEqual(result.shards[4].duplicates, [files[0]])
  assert.deepEqual(result.shards[4].missing, [files[1], files[2]])
  assert.deepEqual(result.shards[4].fullFailuresMissingFromShards, [files[1]])
})
