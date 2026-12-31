import { afterEach, expect, test } from 'bun:test'
import fs from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { digest as workspaceHash } from '../scenarios/select.mjs'
import { expandSelection, freezePlan } from './plan.mjs'
import { readVerifications } from './reader.mjs'
import { publishAttempt } from './snapshot.mjs'
import { openStore } from './store.mjs'

const roots = []
function setup() {
  const root = fs.mkdtempSync(join(fs.realpathSync(tmpdir()), 'reader-'))
  roots.push(root)
  const dir = join(root, '.playwright', 'verification')
  const current = {
    workspaceId: workspaceHash(root).slice(0, 16),
    candidateCommit: 'a'.repeat(40),
    workspaceDigest: 'b'.repeat(64),
  }
  return { root, dir, current }
}

afterEach(() => {
  for (const root of roots.splice(0)) fs.rmSync(root, { recursive: true, force: true })
})

function fixture(source = 'local') {
  const { root, dir, current } = setup()
  const store = openStore(dir, { now: () => 50 })
  const key = 'private-value'
  const producer = {
    producerId: 'compile',
    runner: 'compile',
    shard: 1,
    side: 'candidate',
    required: true,
    cleanupRequired: false,
    maxRetries: 0,
    native: { workflow: 'private-value', run: 'local', job: 'compile', attempt: 1 },
    items: [{ key, targets: [{ id: 'comment.page', steps: [] }], sampleRequired: false }],
    selection: expandSelection([key], [key], [key]),
  }
  const plan = freezePlan({
    ...current,
    version: 1,
    baseCommit: current.candidateCommit,
    mode: 'workspace',
    scope: 'targeted',
    source,
    tools: { node: '24.12.0', extra: 'private-value' },
    policy: { profile: 'comment-page' },
    environment: { cache: 'private-value' },
    sampling: {},
    resources: [],
    changes: [{ pathDigest: 'private-value' }],
    producers: [producer],
  })
  const bind = store.create(plan, { label: 'private-value', initiator: 'cli' })
  const id = bind.verificationId
  const report = {
    ...bind,
    runner: producer.runner,
    producerId: producer.producerId,
    shard: 1,
    native: producer.native,
    side: producer.side,
    status: 'finished',
    exitCode: 0,
    cleanup: 'none',
    artifactDigest: 'd'.repeat(64),
    records: [{ key, retry: 0, status: 'passed', durationMs: 4, steps: [], sampleValid: true }],
  }
  function seal() {
    publishAttempt(store, bind, {
      current,
      reports: [report],
      observations: [{ producerId: 'compile', coverage: 'immutable', version: current }],
      state: 'finished',
      now: 100,
      timeline: { startedAt: 30, wallMs: 70, firstFeedbackMs: 8, metrics: { privateValue: 123 } },
    })
  }
  return { root, dir, current, store, plan, bind, id, seal }
}

test('空库和只读模式不创建目录或锁，拒绝越界标识和符号链接', async () => {
  const { root, dir, current } = setup()
  expect(await readVerifications(root)).toEqual({
    runs: [],
    unavailable: 0,
    workspaceId: current.workspaceId,
  })
  expect(fs.readdirSync(root)).toEqual([])
  expect(await readVerifications(root, { id: '../outside', attempt: 1 })).toBeNull()
  fs.symlinkSync(setup().root, join(root, '.playwright'))
  await expect(readVerifications(root)).rejects.toThrow('verification unavailable')
  fs.unlinkSync(join(root, '.playwright'))
  openStore(dir)
  expect(() => openStore(dir, { readOnly: true }).gc()).toThrow('read-only')
  expect(fs.readdirSync(dir)).toEqual([])
})

test('逐次展示，严格投影并按工作区版本刷新时效', async () => {
  const { root, current, bind, id, seal, store, plan } = fixture()
  seal()
  store.retry(bind, 'retry', plan)
  const index = await readVerifications(root, { current, now: 120 })
  expect(index.runs.map((row) => row.attempt)).toEqual([2, 1])
  const result = await readVerifications(root, { current, id, attempt: 1 })
  expect(result.row).toEqual(index.runs[1])
  expect(result.row).toMatchObject({
    startedAt: 30,
    wallMs: 70,
    firstFeedbackMs: 8,
    verified: true,
  })
  expect(result.plan.changes).toBe(1)
  expect(result.plan.tools).toEqual({ node: '24.12.0' })
  expect(JSON.stringify(result)).not.toContain('private-value')
  expect(result.snapshot.runners[0].producers[0].executions[0].key).toBe(
    result.plan.producers[0].selection.adopted[0],
  )
  const stale = await readVerifications(root, {
    current: { ...current, workspaceDigest: 'e'.repeat(64) },
    id,
    attempt: 1,
  })
  expect(stale.row).toMatchObject({ freshness: 'stale', verified: false, verdict: 'passed' })
})

test('损坏尝试与错树运行独立隔离，详情统一返回空值', async () => {
  const { root, dir, current, bind, id, seal, store, plan } = fixture()
  seal()
  store.retry(bind, 'retry', plan)
  const input = { ...plan }
  delete input.planDigest
  const foreign = store.create(freezePlan({ ...input, workspaceId: 'other' }))
  fs.writeFileSync(join(dir, id, 'attempts/2/attempt.json'), 'broken')
  const index = await readVerifications(root, { current })
  expect(index.unavailable).toBe(2)
  expect(index.runs.map((row) => row.attempt)).toEqual([1])
  expect(await readVerifications(root, { current, id, attempt: 2 })).toBeNull()
  expect(
    await readVerifications(root, { current, id: foreign.verificationId, attempt: 1 }),
  ).toBeNull()
  await expect(
    readVerifications(root, { current: { ...current, workspaceId: 'other' } }),
  ).rejects.toThrow('invalid verification workspace')
})

test('缺失前次尝试时仍能展开后续记录', async () => {
  const { root, dir, current, bind, id, seal, store, plan } = fixture()
  seal()
  store.retry(bind, 'retry', plan)
  fs.rmSync(join(dir, id, 'attempts/1'), { recursive: true })
  const index = await readVerifications(root, { current })
  expect(index.unavailable).toBe(1)
  expect(index.runs.map((row) => row.attempt)).toEqual([2])
})

test('导入的匹配版本只能作为历史证据', async () => {
  const { root, current, id, seal } = fixture('import')
  seal()
  const result = await readVerifications(root, { current, id, attempt: 1 })
  expect(result.row).toMatchObject({
    source: 'import',
    verdict: 'passed',
    freshness: 'unknown',
    verified: false,
  })
  expect(result.snapshot.freshness).toBe('unknown')
})

test('连续事件中的首次失败在后续心跳后仍可展示', async () => {
  const { root, current, id, store, bind } = fixture()
  const errorRef = 'failure-' + 'a'.repeat(64)
  const event = { ...bind, producerId: 'compile', planned: 1, completed: 0 }
  store.append(bind, { ...event, sequence: 1, at: 60, phase: 'progress', errorRef })
  store.append(bind, { ...event, sequence: 2, at: 70, phase: 'heartbeat' })
  const result = await readVerifications(root, { current, id, attempt: 1, now: 80 })
  expect(result.snapshot.activity.firstFailure).toEqual({ producerId: 'compile', errorRef, at: 60 })
})

test('缺分片、阻塞与失联不会在重新读取时签收', async () => {
  for (const kind of ['missing', 'blocked', 'timeout']) {
    const { root, store, bind, plan, current, id } = fixture()
    if (kind === 'timeout')
      store.append(bind, {
        ...bind,
        producerId: 'compile',
        phase: 'start',
        planned: 1,
        completed: 0,
        sequence: 1,
        at: 50,
      })
    else
      publishAttempt(store, bind, {
        state: 'finished',
        current,
        now: 100,
        reports:
          kind === 'missing'
            ? []
            : [
                {
                  ...bind,
                  producerId: 'compile',
                  runner: 'compile',
                  shard: 1,
                  native: plan.producers[0].native,
                  side: 'candidate',
                  status: 'blocked',
                  reason: 'dirty-checkout',
                  exitCode: null,
                  records: [],
                  cleanup: 'none',
                  artifactDigest: 'd'.repeat(64),
                },
              ],
      })
    const { snapshot } = await readVerifications(root, { current, id, attempt: 1, now: 40000 })
    expect(snapshot.verified).toBe(false)
    if (kind === 'timeout') {
      expect(snapshot.state).toBe('unknown')
      expect(snapshot.activity.timedOut).toEqual(['compile'])
    } else
      expect(
        snapshot.reasons.some(
          (issue) => issue.code === (kind === 'missing' ? 'missing-report' : 'blocked'),
        ),
      ).toBe(true)
  }
})
