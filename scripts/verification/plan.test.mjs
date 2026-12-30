import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdtempSync, renameSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { assertPlan, binding, digest, expandSelection, freezePlan } from './plan.mjs'
import { fixedAdmission, inspectWorkspace, provenance } from './workspace.mjs'

const input = {
  version: 1,
  workspaceId: 'test',
  baseCommit: 'a'.repeat(40),
  candidateCommit: 'b'.repeat(40),
  workspaceDigest: digest([]),
  source: 'local',
  mode: 'workspace',
  scope: 'targeted',
  policy: { version: 1 },
  tools: {},
  environment: {},
  sampling: {},
  producers: [
    {
      producerId: 'sql',
      runner: 'sql',
      native: { workflow: 'local', run: 'local', job: 'sql', attempt: 1 },
      shard: 1,
      side: 'candidate',
      required: true,
      cleanupRequired: false,
      maxRetries: 0,
      items: [],
    },
  ],
  resources: [],
}

test('计划按内容冻结，环境、策略和清理要求不能换用旧摘要', () => {
  const plan = freezePlan(input)
  assert.equal(digest({ a: 1, b: 2 }), digest({ b: 2, a: 1 }))
  assert.throws(() => digest({ a: undefined }))
  assert.throws(() => {
    plan.policy.version = 2
  })
  assertPlan(JSON.parse(JSON.stringify(plan)))
  for (const patch of [
    { environment: { os: 'other' } },
    { policy: { version: 2 } },
    { sampling: { size: 1 } },
    { scope: 'full' },
    { tools: { mix: 'next' } },
    { resources: [{ id: 'db', owner: 'sql', cleanupRequired: true, isolation: 'exclusive' }] },
  ]) {
    assert.throws(() => assertPlan({ ...plan, ...patch }))
  }
  assert.throws(() => freezePlan({ ...input, producers: [...input.producers, ...input.producers] }))
  assert.throws(() => binding(plan, '../x'))
  assert.equal(binding(plan, 'run', 2).attempt, 2)
})

test('原生全量展开不被选择集收窄，保留同名实例和未命中原因', () => {
  const found = ['A', 'A', 'B', 'C']
  const plan = expandSelection(found, ['A', 'C'], ['B', 'C'])
  assert.deepEqual(plan.adopted, ['A', 'A', 'C'])
  assert.deepEqual(plan.removed, ['A', 'A'])
  assert.deepEqual(plan.added, ['B'])
  assert.deepEqual(plan.retained, ['C'])
  assert.deepEqual(expandSelection(found, ['A'], ['B'], 'full').adopted, found)
  assert.deepEqual(expandSelection(found, ['Z'], []).adopted, found)
})

test('工作区版本覆盖重命名、暂存、删除和未跟踪内容，固定服务只允许干净同版本', (t) => {
  const cwd = mkdtempSync(join(tmpdir(), 'verification-input-'))
  t.after(() => rmSync(cwd, { recursive: true, force: true }))
  const git = (...args) =>
    execFileSync('git', args, {
      cwd,
      env: { ...process.env, GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_NOSYSTEM: '1' },
    })
  git('init', '-q')
  const write = (file, s) => writeFileSync(join(cwd, file), s)
  write('a', 'one')
  git('add', 'a')
  const commit = () =>
    git('-c', 'user.name=Test', '-c', 'user.email=test@example.org', 'commit', '-qm', 'fixture')
  commit()
  const clean = inspectWorkspace(cwd)
  assert.equal(fixedAdmission(clean, clean), null)
  renameSync(join(cwd, 'a'), join(cwd, 'b'))
  const dirty = inspectWorkspace(cwd)
  assert.equal(dirty.changes.length, 2)
  assert.equal(dirty.changes.filter((f) => !f.hash).length, 1)
  assert.equal(fixedAdmission(dirty, dirty), 'dirty-checkout')
  write('b', 'two')
  assert.notEqual(inspectWorkspace(cwd).workspaceDigest, dirty.workspaceDigest)
  git('add', '-A')
  assert.equal(inspectWorkspace(cwd).changes.length, 2)
  commit()
  const newHead = inspectWorkspace(cwd, clean.candidateCommit)
  assert.equal(newHead.changes.length, 2)
  assert.equal(newHead.workspaceDigest, clean.workspaceDigest)
  assert.equal(fixedAdmission(clean, newHead), 'version-mismatch')
  symlinkSync(join(cwd, 'b'), join(cwd, 'link'))
  assert.throws(() => inspectWorkspace(cwd))
})

test('阶段抽查、漂移恢复和监测断档均不能签收，保留不可变历史的独立结论', () => {
  const plan = { ...input, producers: [...input.producers, { producerId: 'compile' }] }
  const observation = { producerId: 'sql', coverage: 'monitored', version: input }
  const changed = { ...input, workspaceDigest: digest('changed') }
  const events = [
    { ...observation, producerId: 'compile' },
    { ...observation, version: changed },
    observation,
  ]
  const drift = provenance(plan, events, input)
  assert.equal(drift.freshness, 'stale')
  assert.deepEqual(drift.untrusted, ['sql'])
  for (const coverage of ['gap', 'sampled', 'overflow']) {
    const gap = provenance(plan, [{ ...observation, coverage }, observation], input)
    assert.equal(gap.freshness, 'unknown')
    assert.deepEqual(gap.untrusted, ['sql'])
  }
  const past = provenance(plan, [{ ...observation, coverage: 'immutable' }], changed)
  assert.equal(past.freshness, 'stale')
  assert.deepEqual(past.untrusted, [])
  assert.equal(provenance(plan, [], null).freshness, 'unknown')
})

test('不能以候选切片替换完整展开，禁止明文环境与未登记输入', () => {
  const producer = input.producers[0]
  const selection = expandSelection(['A', 'B'], ['A'], ['B'], 'full')
  const altered = {
    ...producer,
    selection,
    items: [{ key: 'B', targets: [], sampleRequired: true }],
  }
  assert.throws(() => freezePlan({ ...input, producers: [altered] }))
  assert.throws(() => freezePlan({ ...input, environment: { token: 'secret' } }))
  assert.throws(() => freezePlan({ ...input, tools: { root: '/private/checkout' } }))
  assert.throws(() => freezePlan({ ...input, raw: 'unknown' }))
})
