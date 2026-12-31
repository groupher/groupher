import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { beginCost, finishCost, reviewCost } from './dev-cost.mjs'
import { key } from './archive.mjs'

function fixture(t) {
  const dir = mkdtempSync(join(tmpdir(), 'testgraph-cost-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const api = join(dir, 'api'),
    mix = join(api, '_build/test/lib/groupher_server/.mix')
  mkdirSync(mix, { recursive: true })
  writeFileSync(join(mix, 'compile.test_stale'), 'native-manifest-do-not-write')
  writeFileSync(join(dir, 'discovery.json'), 'existing-discovery-do-not-write')
  const snapshot = {
    head: 'input-hash',
    tests: ['test/a_test.exs', 'test/b_test.exs'],
    files: { 'lib/a.ex': 'file-hash' },
  }
  const input = {
    api,
    root: dir,
    workspace: {
      candidateCommit: 'commit',
      baseCommit: 'base',
      workspaceDigest: 'workspace',
      secret: 'do-not-record',
    },
    version: 'tool-env-hash',
    snapshot,
    args: ['--seed', '42', '--exclude', 'skip_ci', 'secret-token'],
    full: true,
    changed: ['backend/api/lib/a.ex'],
    dir,
    folder: join(dir, 'run'),
    id: 'run',
  }
  const ctx = beginCost(input)
  const actual = snapshot.tests.map((file, i) => ({
    file,
    module: `Case${i}`,
    name: 'test same name',
    status: 'passed',
    durationUs: 100,
    atUs: 1000,
  }))
  const finish = (overrides = {}) =>
    finishCost(ctx, {
      summary: {
        exit: 0,
        issues: [],
        times: {
          total: 100,
          tools: 10,
          maintain: 20,
          read: 2,
          discovery: 18,
          plan: 5,
          'batch-1': 60,
        },
      },
      actual,
      after: snapshot,
      ...overrides,
    })
  return { dir, api, mix, input, ctx, actual, snapshot, finish }
}
test('只读原生基线与冻结上下文，不记录秘密或执行/更新缓存', (t) => {
  const f = fixture(t)
  assert.ok(Object.isFrozen(f.ctx))
  assert.ok(Object.isFrozen(f.ctx.input))
  assert.equal(
    readFileSync(join(f.mix, 'compile.test_stale'), 'utf8'),
    'native-manifest-do-not-write',
  )
  assert.equal(
    readFileSync(join(f.dir, 'discovery.json'), 'utf8'),
    'existing-discovery-do-not-write',
  )
  assert.equal(JSON.stringify(f.ctx).includes('secret-token'), false)
  assert.equal(JSON.stringify(f.ctx).includes('do-not-record'), false)
  assert.equal(f.ctx.cache.native, 'manifest-present-unverified')
  f.input.snapshot.tests.push('test/new_test.exs')
  assert.equal(f.ctx.tests.length, 2)
})
test('总墙钟与嵌套维护和启动执行分列，不把并发duration算墙钟', (t) => {
  const { finish } = fixture(t)
  const r = finish()
  assert.equal(r.timings.totalWallMs, 100)
  assert.equal(r.timings.maintenanceWallMs, 20)
  assert.equal(r.timings.batchWallMs, 60)
  assert.equal(r.timings.startupMs, null)
  assert.equal(r.timings.executionOnlyMs, null)
  assert.equal(r.native.durationWorkUs, 200)
  assert.equal(r.savingsMs, null)
  assert.equal(r.comparable, false)
})
test('同输入候选文件/必测与真实执行差集可核查但不授权排除', (t) => {
  const { finish, input } = fixture(t)
  const r = finish({
    shadow: {
      workspace: input.workspace,
      head: 'input-hash',
      version: 'tool-env-hash',
      files: ['test/a_test.exs'],
      requiredFiles: ['test/b_test.exs'],
      scanMs: 2,
    },
  })
  assert.deepEqual(r.contract.missingRequiredInCandidate, ['test/b_test.exs'])
  assert.deepEqual(r.contract.nativeOutsideCandidate, ['test/b_test.exs'])
  assert.equal(r.feedbackOnly, true)
  assert.equal(r.requiresFull, true)
})
test('旧输入候选、重复文件和未知文件不冒充有效证据', (t) => {
  const { finish } = fixture(t)
  for (const shadow of [
    { head: 'old', version: 'tool-env-hash', files: [], requiredFiles: [] },
    {
      head: 'input-hash',
      version: 'tool-env-hash',
      files: ['test/a_test.exs', 'test/a_test.exs'],
      requiredFiles: [],
    },
    {
      head: 'input-hash',
      version: 'tool-env-hash',
      files: ['test/missing_test.exs'],
      requiredFiles: [],
    },
  ])
    assert.equal(finish({ shadow }).contract.available, false)
})
test('独立原生身份核销拒绝漏选、重复及输入漂移', (t) => {
  const { finish, actual } = fixture(t)
  assert.equal(finish({ actual: actual.slice(0, 1) }).native.complete, false)
  assert.equal(finish({ actual: [...actual, actual[0]] }).native.complete, false)
  assert.equal(finish({ after: { head: 'other' } }).native.complete, false)
  assert.equal(
    finish({ plan: { producers: [{ items: [{ key: 'missing-key' }] }] } }).native.complete,
    false,
  )
  assert.equal(
    finish({ plan: { producers: [{ items: actual.map((r) => ({ key: key(r) })) }] } }).native
      .complete,
    true,
  )
})
test('stale空跑与失败退出如实记录，不提升为全量基线或收益', (t) => {
  const f = fixture(t)
  const stale = beginCost({ ...f.input, full: false })
  const r = finishCost(stale, {
    summary: { exit: 0, batches: [{ empty: true, exit: 0 }], times: { total: 4 } },
    actual: [],
    after: f.snapshot,
  })
  assert.equal(r.native.noStaleEvents, true)
  assert.equal(r.native.complete, false)
  assert.equal(r.nativeMode, 'stale')
  assert.equal(r.timings.batchWallMs, null)
  assert.equal(r.savingsMs, null)
  assert.equal(f.finish({ summary: { exit: 2, times: {} } }).native.complete, false)
})
test('缺失字段不补零且不可序列化异常不影响合法报告', (t) => {
  const f = fixture(t)
  const r = f.finish({ summary: { exit: 0 } })
  assert.equal(r.timings.totalWallMs, null)
  assert.equal(r.timings.planningMs, null)
  assert.doesNotThrow(() => JSON.stringify(r))
  assert.equal(f.finish({ actual: [{ file: '../bad', status: 'passed' }] }).native.complete, false)
})

test('非默认Mix上下文不读取默认原生清单', (t) => {
  const f = fixture(t)
  const old = process.env.MIX_BUILD_PATH
  process.env.MIX_BUILD_PATH = '/custom-do-not-record'
  try {
    const ctx = beginCost(f.input)
    assert.equal(ctx.manifests['compile.test_stale'].state, 'unavailable')
    assert.equal(JSON.stringify(ctx).includes('/custom-do-not-record'), false)
    const r = finishCost(ctx, { summary: { exit: 0 }, actual: f.actual, after: f.snapshot })
    assert.equal(r.afterBaseline.manifests['compile.test_stale'].state, 'unavailable')
  } finally {
    if (old === undefined) delete process.env.MIX_BUILD_PATH
    else process.env.MIX_BUILD_PATH = old
  }
})
test('结束后的只读manifest摘要可对账但不自动可信', (t) => {
  const f = fixture(t),
    before = f.ctx.manifests['compile.test_stale'].sha256
  writeFileSync(join(f.mix, 'compile.test_stale'), 'native-normal-run-updated')
  const r = f.finish()
  assert.notEqual(r.afterBaseline.manifests['compile.test_stale'].sha256, before)
  assert.equal(r.afterBaseline.trust, 'read-only-unverified')
})
test('suite原生时间与外部开销分列，首事件包括第一个测试不能叫启动', (t) => {
  const f = fixture(t)
  const r = f.finish({
    summary: {
      exit: 0,
      times: { 'batch-1': 60 },
      batches: [{ label: 'batch-1', suiteRunUs: 40000, launchToFirstEventMs: 25 }],
    },
  })
  assert.equal(r.timings.suiteRunMs, 40)
  assert.equal(r.timings.outsideSuiteWallMs, 20)
  assert.equal(r.timings.launchToFirstEvents[0].ms, 25)
  assert.equal(r.timings.startupMs, null)
  const invalid = f.finish({
    summary: { exit: 0, times: { 'batch-1': 1 }, batches: [{ suiteRunUs: 40000 }] },
  })
  assert.equal(invalid.timings.outsideSuiteWallMs, null)
})
test('异常空stale不能当成功空跑', (t) => {
  const f = fixture(t),
    ctx = beginCost({ ...f.input, full: false })
  const r = finishCost(ctx, { summary: { exit: 0, batches: [] }, actual: [], after: f.snapshot })
  assert.equal(r.native.complete, false)
  assert.equal(r.native.noStaleEvents, false)
})

test('离线对账不串用其他补丁或缓存，指纹相同也不能签收', (t) => {
  const { finish } = fixture(t)
  const r = structuredClone(finish())
  const shadow = { ...r.binding, files: [r.inventoryFiles[0]], requiredFiles: r.inventoryFiles }
  const p = structuredClone(r)
  p.runId = 'prior'
  const manifest = { state: 'present', sha256: 'a'.repeat(64) }
  p.afterBaseline.manifests['compile.elixir'] = manifest
  r.baseline.manifests['compile.elixir'] = manifest
  const review = reviewCost(r, shadow, p)
  assert.equal(review.priorManifestMatch, true)
  assert.equal(review.comparable, false)
  assert.deepEqual(review.contract.missingRequiredInCandidate, ['test/b_test.exs'])
  p.afterBaseline.manifests['compile.test_stale'].sha256 = 'different'
  assert.equal(reviewCost(r, shadow, p).priorManifestMatch, false)
  assert.equal(
    reviewCost(r, { ...shadow, workspace: { ...shadow.workspace, baseCommit: 'other' } }).contract
      .available,
    false,
  )
})
