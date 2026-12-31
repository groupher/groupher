import assert from 'node:assert/strict'
import { mkdtempSync, realpathSync, readdirSync, rmSync, unlinkSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { appendEvent } from './events.mjs'
import { commentFixture } from './native.mjs'
import { replayComment } from './offline.mjs'
import { freezePlan } from './plan.mjs'
import { publishAttempt, readAttempt } from './snapshot.mjs'
import { openStore } from './store.mjs'

function setup(t, overrides = {}) {
  const root = mkdtempSync(join(realpathSync(tmpdir()), 'verify-snapshot-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))
  const store = openStore(root)
  const { input, reports } = commentFixture()
  const plan = freezePlan({ ...input, ...overrides })
  const bind = store.create(plan)
  return {
    root,
    store,
    plan,
    bind,
    reports: reports.map((r) => ({ ...bind, ...r })),
    observations: plan.producers.map(({ producerId }) => ({
      producerId,
      version: plan,
      coverage: 'immutable',
    })),
  }
}

test('评论分页计划单独查看，无执行报告也无验证结论', (t) => {
  const { root } = setup(t)
  const { snapshot } = replayComment(openStore(join(root, 'dry')), { planOnly: true })
  assert.equal(snapshot.state, 'planned')
  assert.equal(snapshot.verdict, 'incomplete')
  assert.equal(snapshot.counts.planned, 12)
  assert.equal(snapshot.counts.completed, 0)
  assert.equal(snapshot.verified, false)
})

test('真实文件封存后读取不新增运行，迟到事件、缺快照和工作区变化不改历史', (t) => {
  const { root, store, bind, plan, reports, observations } = setup(t)
  const path = store.eventsPath(bind, 'compile')
  const event = {
    ...bind,
    producerId: 'compile',
    phase: 'start',
    at: 1,
    sequence: 1,
    planned: 1,
    completed: 0,
  }
  appendEvent(path, event)
  appendEvent(path, { ...event, phase: 'finish', sequence: 3, completed: 1 })
  assert.equal(readAttempt(store, bind).state, 'unknown')
  const final = publishAttempt(store, bind, {
    reports,
    observations,
    current: plan,
    state: 'finished',
  })
  assert.equal(final.verdict, 'passed')
  assert.equal(final.verified, false)
  assert.equal(final.activity.gaps.length, 1)
  appendEvent(path, { ...event, completed: 1 })
  unlinkSync(join(root, bind.verificationId, 'attempts/1/snapshot.json'))
  const visited = readAttempt(openStore(root), bind, {
    current: { ...plan, candidateCommit: '9'.repeat(40) },
  })
  assert.equal(visited.freshness, 'stale')
  assert.equal(visited.verdict, 'passed')
  assert.equal(visited.activity.conflicts.length, 0)
  assert.equal(store.read(bind).result.freshness, 'current')
  assert.deepEqual(readdirSync(root), [bind.verificationId])
  assert.throws(() => publishAttempt(store, bind, { state: 'cancelled' }))
})

test('进程失联读回未知，已有失败保留，异轮报告不抵扣重试缺项', (t) => {
  const { root, store, bind, plan, reports, observations } = setup(t)
  const failure = reports[1]
  failure.records[0].status = 'failed'
  failure.records[0].errorRef = 'failure-1'
  failure.exitCode = 2
  appendEvent(store.eventsPath(bind, 'exunit'), {
    ...bind,
    producerId: 'exunit',
    phase: 'progress',
    at: 10,
    sequence: 1,
    planned: 1,
    completed: 1,
  })
  const partial = publishAttempt(store, bind, {
    reports: [failure],
    observations,
    current: plan,
    now: 20,
  })
  assert.equal(partial.verdict, 'failed')
  const interrupted = readAttempt(openStore(root), bind, { current: plan, now: 40000 })
  assert.equal(interrupted.state, 'unknown')
  assert.equal(interrupted.verdict, 'failed')
  publishAttempt(store, bind, {
    reports: reports.filter((r) => r !== failure),
    current: plan,
    state: 'finished',
  })
  const next = store.retry(bind, 'request', plan)
  const mixed = reports.map((r) => (r === failure ? r : { ...r, ...next }))
  const attempt = publishAttempt(store, next, {
    reports: mixed,
    observations,
    current: plan,
    state: 'finished',
  })
  assert.equal(attempt.verdict, 'unknown')
  assert.ok(attempt.missing.some((m) => m.producerId === 'exunit'))
  assert.equal(store.read(bind).result.verdict, 'failed')
})

test('工作区漂移和监测断档跨检查点保留，不允许无归属报告签收', (t) => {
  const { store, bind, plan, reports, observations } = setup(t)
  const start = observations.map((o) => ({ ...o, coverage: 'monitored' }))
  publishAttempt(store, bind, {
    observations: [start[0], { ...start[1], changed: true }],
    current: plan,
  })
  const snapshot = publishAttempt(store, bind, {
    reports,
    observations: start.slice(1),
    current: plan,
    state: 'finished',
  })
  assert.equal(snapshot.freshness, 'stale')
  assert.equal(snapshot.verdict, 'unknown')
  assert.equal(snapshot.runners.find((r) => r.runner === 'compile').verdict, 'passed')
  const other = setup(t)
  const missing = publishAttempt(other.store, other.bind, {
    reports: other.reports,
    current: other.plan,
    state: 'finished',
  })
  assert.equal(missing.verdict, 'unknown')
})

test('冲突事件和必需清理失败阻止签收，阻塞原因与独立结果可见', (t) => {
  for (const mode of ['conflict', 'cleanup', 'blocked']) {
    const { store, bind, plan, reports, observations } = setup(t)
    if (mode === 'conflict') {
      const path = store.eventsPath(bind, 'sql')
      for (const completed of [1, 2])
        appendEvent(path, {
          ...bind,
          producerId: 'sql',
          sequence: 1,
          at: 1,
          phase: 'progress',
          planned: 9,
          completed,
        })
    } else if (mode === 'cleanup') reports[3].cleanup = 'failed'
    else
      Object.assign(reports[3], {
        status: 'blocked',
        exitCode: null,
        records: [],
        reason: 'dirty-checkout',
        cleanup: 'none',
      })
    const snapshot = publishAttempt(store, bind, {
      reports,
      observations,
      current: plan,
      state: 'finished',
    })
    assert.notEqual(snapshot.verdict, 'passed')
    assert.equal(snapshot.runners.find((r) => r.runner === 'exunit').verdict, 'passed')
    if (mode === 'blocked') assert.ok(snapshot.reasons.some((r) => r.reason === 'dirty-checkout'))
  }
})

test('未知附加字段和原始错误文本不落盘，证据键必须先脱敏', (t) => {
  const { store, bind, plan, observations, reports } = setup(t)
  const privateValue = 'Bearer secret /Users/private/person'
  reports[0].records[0].stack = privateValue
  reports[0].native.cookie = privateValue
  reports[0].body = privateValue
  reports[0].records[0].errorRef = privateValue
  assert.throws(() => publishAttempt(store, bind, { reports, observations, current: plan }))
  delete reports[0].records[0].errorRef
  publishAttempt(store, bind, { reports, observations, current: plan, state: 'finished' })
  assert.ok(!JSON.stringify(store.read(bind)).includes(privateValue))
})

test('检查点记录的漂移无法通过恢复同一内容消除，已完成阶段仍可追溯', (t) => {
  const { store, bind, plan, observations, reports } = setup(t)
  const phases = observations.map((o) => ({ ...o, coverage: 'monitored' }))
  publishAttempt(store, bind, {
    observations: phases.slice(0, 1),
    current: { ...plan, workspaceDigest: '8'.repeat(64) },
  })
  const result = publishAttempt(store, bind, {
    reports,
    observations: phases.slice(1),
    current: plan,
    state: 'finished',
  })
  assert.equal(result.freshness, 'stale')
  assert.equal(result.runners.find((r) => r.runner === 'compile').verdict, 'passed')
  assert.equal(result.verdict, 'unknown')
})

test('封存状态与当前范围分别核实，跨树、历史和未复核版本均不能声称当前已验证', (t) => {
  const { store, bind, plan, observations, reports } = setup(t, { policy: { profile: 'test' } })
  const result = publishAttempt(store, bind, {
    reports,
    observations,
    current: plan,
    state: 'finished',
  })
  assert.equal(result.verified, true)
  assert.equal(readAttempt(store, bind, { scope: 'full', current: plan }).verified, false)
  assert.equal(readAttempt(store, bind).freshness, 'unknown')
  assert.equal(
    readAttempt(store, bind, { current: { ...plan, workspaceId: 'other' } }).verified,
    false,
  )
  assert.throws(() => store.read({ ...bind, workspaceId: 'other' }))
  const imported = setup(t, { source: 'import', policy: { profile: 'test' } })
  assert.equal(
    publishAttempt(imported.store, imported.bind, {
      reports: imported.reports,
      observations: imported.observations,
      current: imported.plan,
      state: 'finished',
    }).verified,
    false,
  )
})

test('事件写入遵循配额与外层绑定，已封存尝试拒绝追加', (t) => {
  const { root, store, bind, plan, reports, observations } = setup(t)
  const event = {
    ...bind,
    producerId: 'compile',
    at: 0,
    sequence: 1,
    phase: 'start',
    completed: 0,
    planned: 1,
  }
  assert.throws(() => openStore(root, { maxBytes: 1 }).append(bind, event))
  assert.throws(() => store.append(bind, { ...event, attempt: 2 }))
  store.append(bind, event)
  publishAttempt(store, bind, { reports, observations, current: plan, state: 'finished' })
  assert.throws(() => store.append(bind, event))
})

test('固定服务在脏输入上不能通过，其他执行器正常核销', (t) => {
  const { store, plan, bind, reports, observations } = setup(t, { policy: { fixedSystem: true } })
  const snapshot = publishAttempt(store, bind, {
    reports,
    observations,
    current: plan,
    state: 'finished',
  })
  assert.equal(snapshot.verdict, 'unknown')
  assert.equal(snapshot.runners.find((r) => r.runner === 'system').verdict, 'unknown')
  assert.equal(snapshot.runners.find((r) => r.runner === 'sql').verdict, 'passed')
})

test('后续心跳和重新打开不能抹掉连续流的首个失败引用', (t) => {
  const { store, bind, plan } = setup(t)
  const base = { ...bind, producerId: 'compile', planned: 1, completed: 0 }
  store.append(bind, { ...base, at: 100, sequence: 1, phase: 'start' })
  store.append(bind, {
    ...base,
    at: 200,
    sequence: 2,
    completed: 1,
    phase: 'progress',
    errorRef: 'failure-a',
  })
  store.append(bind, { ...base, at: 300, sequence: 3, completed: 1, phase: 'heartbeat' })
  const snapshot = readAttempt(store, bind, { current: plan, now: 400 })
  assert.deepEqual(snapshot.activity.firstFailure, {
    producerId: 'compile',
    at: 200,
    errorRef: 'failure-a',
  })
  assert.equal(snapshot.state, 'running')
  assert.equal(snapshot.verified, false)
})
