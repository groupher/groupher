import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import { readFileSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { test } from 'node:test'
import { withPrHistoryFixtures } from './helpers/pr-history-fixture.mjs'

import { probe, reconcile } from '../testgraph/vitest-probe.mjs'
import {
  affectedFiles,
  balance,
  compare,
  fileResults,
  verifyFullPlan,
  compatibleRun,
} from './frontend-vitest-report.mjs'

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

test('Vitest 首片按需加深累计差异，历史不可用明确回退原生全量', () => {
  const workflow = readFileSync('.github/workflows/frontend-vitest.yml', 'utf8')
  const body =
    'base=--inventory-only\n' +
    workflow.split('          base=--inventory-only\n')[1].split('          directory=')[0] +
    '\nprintf "%s\\n" "$base"'
  withPrHistoryFixtures(
    ({ checkout, base, head, git }) => {
      const run = (overrides = {}) =>
        spawnSync('bash', ['-c', body], {
          cwd: checkout,
          env: { ...process.env, BASE: base, INDEX: '1', ...overrides },
          encoding: 'utf8',
        })
      const result = run()
      assert.equal(result.status, 0, result.stderr)
      assert.equal(result.stdout.trim(), git(checkout, ['merge-base', base, head]))
      return () => {
        for (const unavailable of ['invalid', 'f'.repeat(40)]) {
          const fallback = run({ BASE: unavailable })
          assert.equal(fallback.status, 0, fallback.stderr)
          assert.equal(fallback.stdout.trim(), '--inventory-only')
          assert.equal(git(checkout, ['rev-parse', 'HEAD']), head)
        }
      }
    },
    { divergedShallow: true },
  )
})

test('PR 首片和分类保留足够历史及缺失回退，汇总仅检出核对脚本与 Bun 入口', () => {
  const workflow = readFileSync('.github/workflows/frontend-vitest.yml', 'utf8')
  const [history, rest] = workflow.split('\n  shards:')
  const [shards, verify] = rest.split('\n  verify:')
  const prDepth = "github.event_name == 'pull_request' && '128' || '20'"
  assert.ok(history.includes(prDepth))
  assert.ok(history.includes('git cat-file -e "$BASE^{commit}"'))
  assert.ok(history.includes('git fetch --no-tags --depth=20 origin "$BASE"'))
  assert.ok(history.includes('gh run download "$run_id"'))
  assert.ok(shards.includes(`matrix.index == 1 && (${prDepth}) || '1'`))
  assert.ok(shards.includes('git fetch --no-tags --unshallow origin'))
  assert.ok(shards.includes('git merge-base "$BASE" HEAD'))
  assert.ok(shards.includes("index: ${{ inputs.ci-plan != '' && fromJSON(inputs.ci-plan).scheduling.vitest.matrix || fromJSON(needs.history.outputs.matrix) }}"))
  assert.ok(workflow.includes("if: inputs.ci-plan == ''"))
  assert.ok(shards.includes('bun scripts/ci/frontend-vitest-report.mjs ci-shard'))
  assert.ok(
    shards.includes("!cancelled() && github.event_name == 'pull_request' && matrix.index == 1"),
  )
  assert.ok(shards.indexOf('ci-shard') < shards.indexOf('ci-probe'))
  assert.ok(verify.includes('REQUIRE_PROBE:'))
  assert.doesNotMatch(shards, /sparse-checkout:/)
  const checkout = verify.split('      - uses: ./.github/actions/setup-bun-runtime')[0]
  for (const path of [
    '.github/actions/setup-bun-runtime',
    'scenarios',
    'scripts/ci',
    'scripts/testgraph',
  ]) {
    assert.ok(checkout.includes(`            ${path}\n`))
  }
  assert.ok(checkout.includes('sparse-checkout: |'))
  assert.ok(verify.includes('bun scripts/ci/frontend-vitest-report.mjs verify'))
  assert.ok(verify.includes('name: frontend-vitest-history'))
  assert.ok(verify.includes('test "$SHARD_RESULT" = success'))
})

test('单文件测试实验必须有原生命中，不改变普通共享输入回退', () => {
  const changed = [files[2]]
  assert.deepEqual(affectedFiles(files, changed, changed, true).files, files)
  assert.deepEqual(affectedFiles(files, changed, changed, true, true).files, changed)
  assert.deepEqual(affectedFiles(files, [], changed, true, true).files, files)
  assert.deepEqual(affectedFiles(files, changed, changed, false, true).files, files)
})

test('同 SHA 独立选测核销用例身份、漏选失败、缺失证据和执行错误', () => {
  const head = 'a'.repeat(40)
  const base = 'b'.repeat(40)
  const changed = [files[0]]
  const plan = {
    files,
    changed,
    base,
    versions: { commit: head },
    affected: { files: changed, reason: 'native' },
  }
  const evidence = {
    head,
    base,
    changed,
    affectedReason: 'native',
    affectedCount: 1,
    selection: { files: changed, scope: 'pr' },
  }
  const row = (file, fullName) =>
    fileResults({
      testResults: [
        {
          name: file,
          status: 'passed',
          assertionResults: [{ fullName, status: 'passed' }],
        },
      ],
    })[0]
  const results = [row(files[0], 'test 1'), { ...row(files[1], 'test 2'), status: 'failed' }]
  const records = [{ commit: head, durationMs: 10, results }]
  const selected = {
    commit: head,
    durationMs: 4,
    status: 0,
    tests: { total: 1 },
    results: [results[0]],
  }
  const compare = (candidate) => reconcile(plan, records, evidence, candidate)
  assert.deepEqual(compare(selected).missedFailures, [files[1]])
  assert.deepEqual(compare(selected).errors, [])
  assert.equal(compare(selected).selectedExecutionMs, 4)
  assert.equal(compare(null).selectedExecutionMs, null)
  for (const bad of [
    null,
    { ...selected, status: 1 },
    { ...selected, commit: base },
    { ...selected, results: [row(files[0], 'different')] },
    { ...selected, results: [{ ...results[0], cases: { count: 0 } }] },
    { ...selected, results: [] },
    { ...selected, results: [results[0], results[0]] },
  ]) {
    assert.ok(compare(bad).errors.length)
  }
  const fallback = reconcile(plan, records, { ...evidence, selection: null }, null)
  assert.equal(fallback.missedFailures, null)
  assert.equal(fallback.selectedTests, null)
})

test('近全量选择不重复执行，窄范围执行失败保留原始状态', (t) => {
  const directory = mkdtempSync(path.join(tmpdir(), 'vitest-probe-'))
  t.after(() => rmSync(directory, { recursive: true, force: true }))
  const head = execFileSync('git', ['rev-parse', 'HEAD'], { encoding: 'utf8' }).trim()
  const inventory = [...files, 'frontend/widget/d.test.ts']
  const run = (affected) => {
    const plan = {
      base: head,
      versions: { commit: head },
      changed: [],
      files: inventory,
      affected: { files: affected },
    }
    writeFileSync(path.join(directory, 'plan.json'), JSON.stringify(plan))
    return probe(
      directory,
      assert.fail,
      (selected) => {
        assert.deepEqual(selected, [files[0]])
        return { status: 1 }
      },
      affectedFiles,
    )
  }
  assert.equal(run(files), 0)
  const evidence = JSON.parse(readFileSync(path.join(directory, 'probe.json')))
  assert.equal(evidence.selection, null)
  assert.equal(evidence.reason, 'wide-selection-no-verified-narrow-sample')
  assert.equal(run([files[0]]), 1)
})

test('动态分片仍逐文件核销全部测试，拒绝遗漏、重复与失败片', () => {
  for (const shardCount of [1, 2, 3, 5]) {
    const selected = Array.from({ length: 10 }, (_, i) => `test/${i}.test.ts`)
    const plan = {
      files: selected,
      shardCount,
      affected: { files: selected, reason: 'full' },
      timings: {},
      partitions: { [shardCount]: balance(selected, {}, shardCount) },
    }
    const records = plan.partitions[shardCount].shards.map((shard) => ({
      status: 0,
      results: shard.files.map((file) => ({ file, status: 'passed' })),
    }))
    assert.deepEqual(verifyFullPlan(plan, records).errors, [])
    assert.ok(verifyFullPlan(plan, records.slice(1)).errors.length)
  }
})

test('失败job重跑接受同run旧成功片，拒绝其他run与未来attempt', () => {
  assert(compatibleRun({ id: 'run', attempt: '1' }, { id: 'run', attempt: '2' }))
  assert(compatibleRun({ id: 'run', attempt: '2' }, { id: 'run', attempt: '2' }))
  assert(!compatibleRun({ id: 'other', attempt: '1' }, { id: 'run', attempt: '2' }))
  assert(!compatibleRun({ id: 'run', attempt: '3' }, { id: 'run', attempt: '2' }))
  assert(!compatibleRun({ id: 'run', attempt: '0' }, { id: 'run', attempt: '2' }))
})
