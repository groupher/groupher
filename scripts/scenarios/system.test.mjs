import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import test from 'node:test'

import { registryInventory } from './registry.mjs'
import { enabledChecks, runPlan } from './run.mjs'
import { digest, makePlan, workingRevision } from './select.mjs'
import { summarizeSystem } from './summary.mjs'
import { discoverSystem, runSystem } from './system.mjs'
import { root } from './validate.mjs'

const requirement = (name, ...steps) => ({ name, required: ['system'], steps })
const entry = (id, tests, ...requirements) => ({
  id,
  registry: 'post.json',
  checks: tests.length ? { system: { tests } } : {},
  requirements,
  triggers: ['backend/api/lib/groupher_server/messaging'],
})
const shared = 'post.edit.add-mention'
const entries = [
  entry(
    'post.edit',
    [shared, 'post.edit.remove'],
    requirement('提及', 'visible'),
    requirement('回落', 'fallback'),
  ),
  entry('comment.reply', [shared], requirement('回复', 'reply')),
]
const inventory = (system, targets = entries) =>
  registryInventory(
    [{ keys: ['read'], source: 'read.spec.ts:1' }],
    [...targets, { id: 'post.detail', checks: { e2e: { tests: ['read'] } } }],
    { system, sql: new Map(), bundle: new Map(), load: new Map() },
    {},
  )
const json = (file) => JSON.parse(readFileSync(file, 'utf8'))

function fixtures(t) {
  const base = join(root, '.playwright/scenarios')
  mkdirSync(base, { recursive: true })
  const dir = mkdtempSync(join(base, 'system-discovery-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const add = (file, key, steps, body) =>
    writeFileSync(
      join(dir, file + '.system.ts'),
      `
    export const key = ${JSON.stringify(key)}
    export const steps = ${JSON.stringify(steps)}
    export async function run(step) { ${body} }
  `,
    )
  add(
    'first',
    shared,
    ['visible', 'reply'],
    "await step('visible', () => {}); await step('reply', () => {})",
  )
  add('second', 'post.edit.remove', ['fallback'], "await step('fallback', () => {})")
  return { dir, add, system: discoverSystem(dir) }
}

test('零用例保留缺口，显式选择和影响选择均不能通过', () => {
  const targets = [entry('post.edit', [], requirement('撤权'))]
  const { units, errors } = inventory(new Map(), targets)
  assert.deepEqual(errors, [])
  for (const scope of [
    { ids: ['post.edit'] },
    { files: ['backend/api/lib/groupher_server/messaging/notice.ex'] },
  ]) {
    const plan = makePlan({ entries: targets, units, checks: ['system'], ...scope })
    const result = summarizeSystem(plan, [], {})
    assert.equal(result.passed, false)
    assert.deepEqual(result.results, [{ id: 'post.edit', name: '撤权', status: 'missing' }])
  }
})

test('拒绝重复定义、重复引用、悬空、无归属及歧义步骤', (t) => {
  const { dir, add, system } = fixtures(t)
  const invalid = (targets, pattern) =>
    assert.match(inventory(system, targets).errors.join(), pattern)
  invalid([entry('post.edit', [shared, shared], requirement('提及', 'visible'))], /引用无效/)
  invalid([entry('post.edit', ['missing'], requirement('提及', 'visible'))], /悬空/)
  invalid([], /未登记 system/)
  invalid([entry('post.edit', [shared], requirement('提及', 'unknown'))], /步骤缺失/)
  add('other', 'post.edit.other', ['visible'], '')
  assert.match(
    inventory(discoverSystem(dir), [
      entry('post.edit', [shared, 'post.edit.other'], requirement('提及', 'visible')),
    ]).errors.join(),
    /归属不唯一/,
  )
  add('duplicate', shared, ['reply'], '')
  assert.throws(() => discoverSystem(dir), /重复 System 执行键/)
})

test('原生执行按键去重，逐项核销并拒绝漏步骤、缺分片、重复及错版本产物', (t) => {
  const { dir, system } = fixtures(t)
  const { units, errors } = inventory(system)
  assert.deepEqual(errors, [])
  const candidate = execFileSync('git', ['rev-parse', 'HEAD'], {
    cwd: root,
    encoding: 'utf8',
  }).trim()
  const identity = {
    candidate,
    baseline: candidate,
    revision: process.env.GITHUB_ACTIONS === 'true' ? candidate : workingRevision(),
  }
  const plan = makePlan({ entries, units, ids: ['post.edit'], checks: ['system'], identity })
  assert.deepEqual(plan.selected.system[shared].owners, ['post.edit', 'comment.reply'])
  for (const file of [
    system.get(shared).source,
    'scenarios/support/actors/user.ts',
    'backend/api/lib/groupher_server/messaging/notice.ex',
  ]) {
    const affected = makePlan({ entries, units, files: [file], checks: ['system'] })
    assert.deepEqual(affected.selected.system[shared].owners, ['post.edit', 'comment.reply'])
  }
  const output = runPlan(
    plan,
    {
      check: ['system'],
      side: 'candidate',
      output: process.env.SCENARIO_CONTRACT_OUTPUT ?? join(dir, 'run'),
    },
    system,
  )
  const reports = [...system.keys()].map((key) => json(join(output, 'system', key, 'report.json')))
  const { run, attempt, workflow, job } = reports[0]
  const summarize = (parts) => summarizeSystem(plan, parts, { run, attempt, workflow, job })
  const summary = summarize(reports)
  writeFileSync(join(output, 'summary.json'), JSON.stringify(summary, null, 2))
  assert.equal(summary.passed, true)
  assert.equal(summary.count, 2)
  assert.equal(summary.results.length, 3)
  const [first, second] = reports
  const steps = first.samples[0].steps.slice(0, 1)
  const samples = [{ ...first.samples[0], steps }]
  const missing = summarize([{ ...first, samples, artifact: digest(samples) }, second])
  assert.equal(missing.passed, false)
  assert.equal(missing.results.find(({ name }) => name === '回复').status, 'not_run')
  assert.equal(missing.results.find(({ name }) => name === '提及').status, 'passed')
  for (const parts of [
    [first],
    [first, { ...first, side: 'baseline' }, second],
    [first, first, second],
    [{ ...first, revision: 'other' }, second],
    [{ ...first, artifact: 'changed' }, second],
    [{ ...first, status: 1 }, second],
  ]) {
    assert.equal(summarize(parts).passed, false)
  }
  assert.throws(() => summarizeSystem({ ...plan, systemGaps: [] }, reports, {}), /计划摘要/)
})

test('捕获重复或未知步骤异常后仍失败，保留已通过步骤与原生退出状态', (t) => {
  const { dir, add } = fixtures(t)
  for (const name of ['visible', 'unknown']) {
    add(
      name,
      name,
      ['visible'],
      `
      await step('visible', () => {})
      try { await step('${name}', () => {}) } catch {}
    `,
    )
  }
  const units = discoverSystem(dir)
  const selected = {
    system: Object.fromEntries(['visible', 'unknown'].map((key) => [key, units.get(key)])),
  }
  const result = runSystem({ selected }, dir, units)
  assert.equal(result.status, 1)
  for (const part of result.shards) {
    assert.equal(part.status, 1)
    assert.equal(part.samples[0].status, 'failed')
    assert.equal(part.samples[0].reason, '未知或重复步骤')
    assert.deepEqual(part.samples[0].steps, [{ step: 'visible', status: 'passed' }])
  }
})

test('声明校验失败有对应分片，其余执行键仍可核销', (t) => {
  const { dir, system } = fixtures(t)
  const selected = { system: Object.fromEntries(system) }
  selected.system[shared] = { ...system.get(shared), steps: ['changed'] }
  const { shards } = runSystem({ selected }, dir, system)
  assert.equal(shards[0].shard, shared)
  assert.equal(shards[0].status, 1)
  assert.equal(shards[1].status, 0)
})

test('默认命令遇到仅缺口或未选 System 时保留原有执行范围', () => {
  for (const targets of [[], [entry('post.edit', [], requirement('撤权'))]]) {
    const plan = makePlan({ entries: targets, units: {}, full: true })
    assert.deepEqual(enabledChecks(plan, { side: 'candidate', check: [] }), [
      'e2e',
      'sql',
      'bundle',
      'load',
    ])
    assert.deepEqual(enabledChecks(plan, { side: 'candidate', check: ['system'] }), ['system'])
    assert.deepEqual(enabledChecks(plan, { side: 'candidate', check: ['ssr'] }), ['e2e'])
  }
})
