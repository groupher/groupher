import assert from 'node:assert/strict'
import { test } from 'node:test'

import { affectedFiles, balance, compare, verifyFullPlan } from './frontend-vitest-report.mjs'

const files = [
  'frontend/workspace/a.test.ts',
  'frontend/community/b.test.ts',
  'frontend/core/c.test.ts',
]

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
    affectedFiles(files, [files[2]], ['frontend/workspace/scoped.ts'], true).files,
    [files[2], files[0]].sort(),
  )
  assert.deepEqual(affectedFiles(files, [], ['frontend/core/shared.ts'], true).files, files)
  assert.deepEqual(affectedFiles(files, [], ['pnpm-lock.yaml'], true).files, files)
  for (const path of [
    'frontend/workspace/cloudflare.config.ts',
    'frontend/workspace/app.config.ts',
    'frontend/workspace/.env.example',
    'frontend/workspace/src/styles.css',
    'frontend/workspace/src/routes.gen.ts',
    'frontend/workspace/src/__generated__/operations.ts',
  ]) {
    assert.deepEqual(affectedFiles(files, [], [path], true).files, files)
  }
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

test('requires each of the four assigned shards to succeed and only reports selection misses', () => {
  const fullFiles = [...files, 'frontend/widget/d.test.ts']
  const plan = {
    files: fullFiles,
    affected: { files: [files[0]], reason: 'report-only' },
    timings: {},
    partitions: { 4: balance(fullFiles, {}, 4) },
  }
  const records = plan.partitions[4].shards.map((shard) => ({
    status: 0,
    results: shard.files.map((file) => ({ file, status: 'passed' })),
  }))
  assert.deepEqual(verifyFullPlan(plan, records).errors, [])
  records[1].results[0].status = 'failed'
  records[1].status = 1
  const failed = verifyFullPlan(plan, records)
  assert.deepEqual(
    failed.missedFailures,
    records[1].results.map((item) => item.file),
  )
  assert.ok(failed.errors.some((error) => error.includes('exited with status')))
  records[1].results = []
  assert.ok(verifyFullPlan(plan, records).errors.some((error) => error.includes('omitted')))
})
