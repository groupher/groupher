import assert from 'node:assert/strict'
import { test } from 'node:test'
import { mkdirSync, readFileSync, writeFileSync, rmSync, existsSync } from 'node:fs'
import { tempDir } from '../verification/test-fixtures.mjs'
import { join } from 'node:path'
import {
  runContinuous,
  continuousPath,
  readContinuous,
  feedbackFiles,
  continuousStatus,
  finalReceiptDigest,
} from './continuous.mjs'

function fixture(t) {
  const environment = { CI: process.env.CI, GITHUB_ACTIONS: process.env.GITHUB_ACTIONS }
  delete process.env.CI
  delete process.env.GITHUB_ACTIONS
  t.after(() => {
    for (const [name, value] of Object.entries(environment)) {
      if (value === undefined) delete process.env[name]
      else process.env[name] = value
    }
  })
  const root = tempDir(t, 'testgraph-continuous-')
  mkdirSync(join(root, 'backend/api/test'), { recursive: true })
  for (const file of ['a', 'b'])
    writeFileSync(join(root, 'backend/api/test', file + '_test.exs'), '')
  const folder = join(root, '.playwright/testgraph/00000000-0000-0000-0000-000000000000')
  mkdirSync(folder, { recursive: true })
  const receipt = join(folder, 'result.json')
  const id = '00000000-0000-0000-0000-000000000000'
  const bind = { verificationId: '12345678-1234-4234-8234-123456789abc', attempt: 1 }
  writeFileSync(
    receipt,
    JSON.stringify({ id, bind, exit: 0, full: true, reconciled: 2, issues: [] }),
  )
  return {
    root,
    session: 'series',
    base: 'base',
    args: ['--seed', '42'],
    input: () => ({ digest: 'version', files: ['backend/api/test/a_test.exs'] }),
    runFeedback: async () => ({ exit: 0, failures: [] }),
    runFull: async () => ({
      exit: 0,
      failures: [],
      complete: true,
      inputDigest: 'version',
      id,
      bind,
      receipt,
    }),
  }
}

test('反馈不能签收，任意次数后最终完整验证才兑现义务', async (t) => {
  const options = fixture(t)
  for (let i = 0; i < 5; i++) {
    const result = await runContinuous({ ...options, requiresFull: true })
    assert.equal(result.exit, 0)
    assert.equal(result.state.status, 'pending')
    assert.equal(result.state.final, null)
  }
  let full = 0
  const final = await runContinuous({
    ...options,
    finalize: true,
    runFull: async () => {
      full++
      return options.runFull()
    },
  })
  assert.equal(full, 1)
  assert.equal(final.state.steps.length, 6)
  assert.equal(final.state.requiresFull, true)
  assert.equal(final.state.status, 'complete')
  await assert.rejects(runContinuous(options), /session-complete/)
})

test('最终查询检查输入及受限收据摘要，缺失或篡改不能延续签收', async (t) => {
  const options = fixture(t)
  const result = await runContinuous({ ...options, finalize: true })
  assert.equal(continuousStatus(options.root, options.session, options.input).acceptedCurrent, true)
  assert.equal(
    continuousStatus(options.root, options.session, () => ({ digest: 'new' })).acceptedCurrent,
    false,
  )
  assert.throws(() => finalReceiptDigest(options.root, '/etc/passwd'), /receipt-path/)
  writeFileSync(
    result.state.final.receipt,
    JSON.stringify({ exit: 0, full: true, reconciled: 3, issues: [] }),
  )
  assert.equal(continuousStatus(options.root, options.session, options.input).receiptCurrent, false)
  rmSync(result.state.final.receipt)
  assert.equal(
    continuousStatus(options.root, options.session, options.input).acceptedCurrent,
    false,
  )
})

test('合法 seed 测试失败可回放', (t) => {
  const options = fixture(t)
  const file = 'dev/seed/cases/__test__/seed_test.exs'
  mkdirSync(join(options.root, 'backend/api/dev/seed/cases/__test__'), { recursive: true })
  writeFileSync(join(options.root, 'backend/api', file), '')
  assert.deepEqual(feedbackFiles(options.root, [], [file]), [file])
})

test('失败优先回放并保留；反馈通过后仍待最终核对', async (t) => {
  const options = fixture(t)
  await runContinuous({
    ...options,
    runFeedback: async () => ({ exit: 2, failures: ['test/b_test.exs'] }),
  })
  let selected
  const result = await runContinuous({
    ...options,
    runFeedback: async ({ files }) => {
      selected = files
      return { exit: 0, failures: [] }
    },
  })
  assert.deepEqual(selected, ['test/b_test.exs', 'test/a_test.exs'])
  assert.deepEqual(result.state.pendingFailures, [])
  assert.equal(result.state.status, 'pending')
})

test('首次反馈加入已核对历史 Resolver 模块命中，最终仍必须完整核销', async (t) => {
  const options = fixture(t)
  let feedback = 0
  let full = 0
  const result = await runContinuous({
    ...options,
    input: () => ({
      digest: 'resolver-edit',
      files: ['backend/api/lib/groupher_server_web/resolvers/widgets.ex'],
    }),
    resolveHints: () => ({
      scope: 'resolver-module',
      reason: 'verified-historical-calls',
      files: ['test/b_test.exs'],
      hits: 1,
      archiveDigest: 'verified-archive',
    }),
    runFeedback: async ({ files }) => {
      feedback++
      assert.deepEqual(files, ['test/b_test.exs'])
      return { exit: 0, failures: [] }
    },
    runFull: async () => {
      full++
      return options.runFull()
    },
  })
  assert.equal(feedback, 1)
  assert.equal(full, 0)
  assert.equal(result.state.status, 'pending')
  assert.equal(result.state.steps[0].resolver.scope, 'resolver-module')
  const final = await runContinuous({
    ...options,
    finalize: true,
    resolveHints: () => {
      assert.fail('final must not use feedback hints')
    },
    runFull: async () => {
      full++
      return options.runFull()
    },
  })
  assert.equal(full, 1)
  assert.equal(final.state.status, 'complete')
})

test('历史关系不可用时无候选扩大，已有失败回放仍先反馈', async (t) => {
  const options = fixture(t)
  const unavailable = () => ({ scope: 'resolver-module', reason: 'version', files: [], hits: 0 })
  let full = 0
  const first = await runContinuous({
    ...options,
    input: () => ({
      digest: 'resolver-edit',
      files: ['backend/api/lib/groupher_server_web/resolvers/widgets.ex'],
    }),
    resolveHints: unavailable,
    runFull: async () => {
      full++
      return { exit: 2, failures: ['test/b_test.exs'] }
    },
  })
  assert.equal(full, 1)
  assert.equal(first.state.steps[0].execution, 'full')
  const second = await runContinuous({
    ...options,
    input: () => ({
      digest: 'resolver-edit',
      files: ['backend/api/lib/groupher_server_web/resolvers/widgets.ex'],
    }),
    resolveHints: unavailable,
    runFeedback: async ({ priorityFiles }) => {
      assert.deepEqual(priorityFiles, ['test/b_test.exs'])
      return { exit: 0, failures: [] }
    },
  })
  assert.equal(second.state.steps[1].execution, 'feedback')
  assert.equal(second.state.status, 'pending')
})

test('中断保留先前批次的失败和收据，下次可以回放', async (t) => {
  const options = fixture(t)
  const result = await runContinuous({
    ...options,
    runFeedback: async ({ onProgress }) => {
      onProgress({ failures: ['test/b_test.exs'], receipt: 'partial' })
      throw new Error('incomplete-suite')
    },
  })
  assert.equal(result.exit, 1)
  assert.deepEqual(readContinuous(options.root, options.session).pendingFailures, [
    'test/b_test.exs',
  ])
  assert.equal(result.state.steps[0].receipt, 'partial')
  assert.equal(result.state.steps[0].status, 'interrupted')
  assert.equal(existsSync(continuousPath(options.root, options.session) + '.lock'), false)
})

test('最终缺收据、失败和输入漂移均拒绝签收', async (t) => {
  for (const mode of ['missing', 'failure', 'drift']) {
    const options = fixture(t)
    let reads = 0
    const result = await runContinuous({
      ...options,
      finalize: true,
      input: () => ({ digest: mode === 'drift' ? String(reads++) : 'same', files: [] }),
      runFull: async () => ({
        exit: mode === 'failure' ? 2 : 0,
        failures: [],
        complete: true,
        inputDigest: 'same',
      }),
    })
    if (mode === 'missing')
      assert.equal(result.state.steps[0].error, 'continuous-final-receipt-missing')
    assert.notEqual(result.exit, 0)
    assert.equal(result.state.status, 'pending')
    assert.equal(result.state.final, null)
  }
})

test('空反馈回退全量，显式 full 也执行全量但不提前签收', async (t) => {
  const options = fixture(t)
  options.runFeedback = async () => {
    throw new Error('must not narrow')
  }
  for (const extra of [{ forceFull: true }, { input: () => ({ digest: 'version', files: [] }) }]) {
    const result = await runContinuous({ ...options, ...extra })
    assert.equal(result.exit, 0)
    assert.equal(result.state.status, 'pending')
    assert.equal(result.state.steps.at(-1).execution, 'full')
  }
})

test('拒绝路径逃逸、CI、合同漂移及并发会话，不移除其他锁', async (t) => {
  const options = fixture(t)
  assert.throws(() => continuousPath(options.root, '../escape'), /invalid-continuous-session/)
  assert.throws(() => feedbackFiles(options.root, [], ['test/../bad_test.exs']), /failure-path/)
  await runContinuous(options)
  await assert.rejects(runContinuous({ ...options, args: ['--seed', '43'] }), /contract-changed/)
  const previous = process.env.CI
  process.env.CI = 'true'
  try {
    await assert.rejects(runContinuous(options), /local-only/)
  } finally {
    if (previous === undefined) delete process.env.CI
    else process.env.CI = previous
  }
  const lock = continuousPath(options.root, options.session) + '.lock'
  writeFileSync(lock, 'other owner')
  await assert.rejects(runContinuous(options), /EEXIST/)
  assert.equal(existsSync(lock), true)
})

test('默认周期完成后保留旧收据，新一轮从当前基线重新验证', async (t) => {
  const options = { ...fixture(t), automatic: true, session: 'default' }
  const first = await runContinuous({ ...options, finalize: true })
  assert.equal(first.state.status, 'complete')
  const next = await runContinuous({ ...options, base: 'new' })
  assert.equal(next.state.base, 'new')
  assert.equal(next.state.status, 'pending')
  assert.equal(next.state.steps.length, 1)
  assert.equal(next.state.requiresFull, true)
  assert.ok(existsSync(first.state.final.receipt))
})

test('归档实验不能占用反馈候选，保留全量回退', async (t) => {
  const options = fixture(t)
  const dir = 'backend/api/test/performance/interaction_a0'
  const path = dir + '/archived_test.exs'
  mkdirSync(join(options.root, dir), { recursive: true })
  writeFileSync(join(options.root, path), '')
  const { state } = await runContinuous({
    ...options,
    input: () => ({ digest: 'archived', files: [path] }),
  })
  assert.equal(state.steps[0].execution, 'full')
})

test('全量中断前持久化失败，后续反馈先回放', async (t) => {
  const options = fixture(t)
  const file = 'test/b_test.exs'
  const result = await runContinuous({
    ...options,
    finalize: true,
    runFull: async ({ onProgress }) => {
      onProgress({ failures: [file], receipt: 'partial' })
      throw new Error('interrupted')
    },
  })
  assert.equal(result.exit, 1)
  assert.deepEqual(readContinuous(options.root, options.session).pendingFailures, [file])
  const next = await runContinuous(options)
  assert.equal(next.state.steps.at(-1).files[0], file)
})

test('首尾输入相同但全量监测了不同工作区时拒绝签收', async (t) => {
  for (const inputDigest of ['other', undefined]) {
    const options = fixture(t)
    const result = await runContinuous({
      ...options,
      finalize: true,
      runFull: async () => ({ ...(await options.runFull()), inputDigest }),
    })
    assert.equal(result.exit, 1)
    assert.equal(result.state.status, 'pending')
    assert.equal(result.state.final, null)
  }
})

test('运行后读取输入失败仍保留刚返回的失败', async (t) => {
  const options = fixture(t)
  let reads = 0
  const result = await runContinuous({
    ...options,
    finalize: true,
    input: () => {
      if (reads++) throw new Error('input-drift')
      return options.input()
    },
    runFull: async () => ({ exit: 2, failures: ['test/b_test.exs'] }),
  })
  assert.deepEqual(result.state.pendingFailures, ['test/b_test.exs'])
})

test('最终收据必须匹配本次全量的运行目录和发布身份', async (t) => {
  for (const patch of [
    { id: '11111111-1111-4111-8111-111111111111' },
    { bind: null },
    { bind: { verificationId: '12345678-1234-4234-8234-123456789abc', attempt: 2 } },
    { bind: { verificationId: '11111111-1111-4111-8111-111111111111', attempt: 1 } },
    { publication: 'unavailable' },
  ]) {
    const options = fixture(t)
    const { receipt } = await options.runFull()
    const data = JSON.parse(readFileSync(receipt, 'utf8'))
    writeFileSync(receipt, JSON.stringify({ ...data, ...patch }))
    const result = await runContinuous({ ...options, finalize: true })
    assert.equal(result.exit, 1)
    assert.equal(result.state.status, 'pending')
    assert.equal(result.state.final, null)
  }
})

test('独占锁记录进程身份，退出时保留其他持有者替换的锁', async (t) => {
  const options = fixture(t)
  const lock = continuousPath(options.root, options.session) + '.lock'
  let owner
  await runContinuous({
    ...options,
    runFeedback: async () => {
      owner = JSON.parse(readFileSync(lock, 'utf8'))
      writeFileSync(lock, 'other owner')
      return { exit: 0, failures: [] }
    },
  })
  assert.equal(owner.pid, process.pid)
  assert.ok(owner.startedAt === null || Number.isFinite(Date.parse(owner.startedAt)))
  assert.equal(readFileSync(lock, 'utf8'), 'other owner')
})
