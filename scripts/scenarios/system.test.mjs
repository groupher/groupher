import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import test from 'node:test'

import { registryInventory } from './registry.mjs'
import { enabledChecks, runPlan } from './run.mjs'
import { digest, makePlan, workingRevision } from './select.mjs'
import { summarizeSystem } from './summary.mjs'
import { discoverSystem, runSystem, writeSystemReports } from './system.mjs'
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

test('原生执行按键去重，逐项核销并拒绝漏步骤、缺分片、重复及错版本产物', async (t) => {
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
  const output = await runPlan(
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

test('捕获重复或未知步骤异常后仍失败，保留已通过步骤与原生退出状态', async (t) => {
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
  const result = await runSystem({ selected }, dir, units)
  assert.equal(result.status, 1)
  for (const part of result.shards) {
    assert.equal(part.status, 1)
    assert.equal(part.samples[0].status, 'failed')
    assert.equal(part.samples[0].reason, '未知或重复步骤')
    assert.deepEqual(part.samples[0].steps, [{ step: 'visible', status: 'passed' }])
  }
})

test('声明校验失败有对应分片，其余执行键仍可核销', async (t) => {
  const { dir, system } = fixtures(t)
  const selected = { system: Object.fromEntries(system) }
  selected.system[shared] = { ...system.get(shared), steps: ['changed'] }
  const { shards } = await runSystem({ selected }, dir, system)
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

test('共享键只回链已登记步骤，空步骤按原始目标和路径选择', (t) => {
  const { system } = fixtures(t)
  const targets = [
    { ...entries[0], triggers: ['backend/api/test/groupher_server/messaging'] },
    {
      ...entries[1],
      registry: 'comment.json',
      triggers: ['backend/api/test/groupher_server/cms/comments'],
      requirements: [...entries[1].requirements, requirement('撤权')],
    },
  ]
  const { units, errors } = inventory(system, targets)
  assert.deepEqual(errors, [])
  const choose = (scope) => makePlan({ entries: targets, units, checks: ['system'], ...scope })
  for (const scope of [
    { ids: ['post.edit'] },
    { files: ['scenarios/registry/post.json'] },
    { files: ['backend/api/test/groupher_server/messaging/notice_test.exs'] },
  ]) {
    const plan = choose(scope)
    assert.equal(plan.systemGaps, undefined)
    assert.deepEqual(plan.scenarios['comment.reply'].system, [shared])
    assert.deepEqual(
      plan.selected.system[shared].requirements.map(({ name }) => name),
      ['提及', '回复'],
    )
  }
  for (const scope of [
    { ids: ['comment.reply'] },
    { files: ['backend/api/test/groupher_server/cms/comments/thread.ts'] },
    { full: true },
  ]) {
    assert.deepEqual(choose(scope).systemGaps, [{ id: 'comment.reply', name: '撤权' }])
  }
})

test('Bun 原生超时保留已完成步骤且整体失败', (t) => {
  const { dir, add } = fixtures(t)
  add(
    'hang',
    'hang',
    ['ok', 'wait'],
    `
    await step('ok', () => {})
    await step('wait', () => new Promise(() => {}))
  `,
  )
  const file = join(dir, 'timeout.json')
  const unit = discoverSystem(dir).get('hang')
  const result = spawnSync(
    process.execPath,
    ['test', '--timeout', '120', './scripts/scenarios/system.bun.ts'],
    {
      cwd: root,
      env: { ...process.env, SCENARIO_UNIT: JSON.stringify(unit), SCENARIO_SAMPLE: file },
      encoding: 'utf8',
    },
  )
  assert.equal(result.status, 1)
  assert.match(result.stderr, /timed out after 120ms/)
  assert.deepEqual(json(file), {
    key: 'hang',
    status: 'failed',
    steps: [{ step: 'ok', status: 'passed' }],
    failure: { type: 'interrupted', step: 'wait' },
  })
})

test('损坏的原生样本只影响本分片，后续键继续执行', async (t) => {
  const { dir, add } = fixtures(t)
  add(
    'bad',
    'bad',
    ['ok'],
    `
    await step('ok', () => {})
    await Bun.write(process.env.SCENARIO_SAMPLE, '{')
    process.exit(0)
  `,
  )
  const units = discoverSystem(dir)
  const selected = { system: Object.fromEntries(units) }
  const { status, shards } = await runSystem({ selected }, dir, units)
  assert.equal(status, 1)
  assert.equal(shards[0].shard, 'bad')
  assert.equal(shards[0].reason, '无效原生步骤结果')
  assert.deepEqual(shards[0].samples, [])
  assert.equal(shards[1].status, 0)
  assert.equal(shards[2].status, 0)
})

test('同名后缀分片独立落盘，断言失败仅保留脱敏类别和步骤', async (t) => {
  const { dir, add } = fixtures(t)
  add('example', 'example', ['ok'], "await step('ok', () => {})")
  add(
    'suffix',
    'example.json',
    ['check'],
    `
    const { strict: assert } = await import('node:assert')
    await step('check', () => assert.equal('private-value', 'expected-secret'))
  `,
  )
  const units = discoverSystem(dir)
  const selected = {
    system: { example: units.get('example'), 'example.json': units.get('example.json') },
  }
  const { shards, status } = await runSystem({ selected }, dir, units)
  assert.equal(status, 1)
  writeSystemReports(dir, {}, shards)
  for (const key of Object.keys(selected.system)) {
    assert.equal(json(join(dir, key, 'sample.json')).key, key)
    assert.equal(json(join(dir, key, 'report.json')).shard, key)
  }
  const report = json(join(dir, 'example.json', 'report.json'))
  assert.equal(report.source, units.get('example.json').source)
  assert.deepEqual(report.samples[0].failure, { type: 'assertion', step: 'check' })
  assert.doesNotMatch(JSON.stringify(report), /private-value|expected-secret/)
})

test('受管声明随计划冻结，离线键独立执行，只有已核验清理的分片可通过', async (t) => {
  const { dir, add } = fixtures(t)
  add(
    'plain',
    'plain',
    ['offline'],
    `
    await step('offline', () => {
      if (process.env.SCENARIO_SEED_RUN || process.env.SCENARIO_INSTANCE_ID ||
          process.env.SCENARIO_HEAD || process.env.GROUPHER_USER_TOKEN)
        throw new Error('Unexpected managed identity')
    })
  `,
  )
  writeFileSync(
    join(dir, 'managed.system.ts'),
    `
    export const key = 'managed'
    export const steps = ['observed']
    export const environment = 'local'
    export const seedUsers = ['member']
    export async function run() { throw new Error('No live access in fixture') }
  `,
  )
  const system = discoverSystem(dir)
  const targets = [
    entry('post.edit', ['plain'], requirement('离线', 'offline')),
    entry('comment.reply', ['managed'], requirement('受管', 'observed')),
  ]
  const { units } = inventory(system, targets)
  const plan = makePlan({
    entries: targets,
    units,
    checks: ['system'],
    full: true,
    identity: { candidate: 'a'.repeat(40), revision: 'b'.repeat(64) },
  })
  assert.equal(plan.selected.system.managed.environment, 'local')
  assert.deepEqual(plan.selected.system.managed.seedUsers, ['member'])
  assert.equal(plan.selected.system.plain.environment, undefined)
  const base = {
    version: 1,
    plan: plan.id,
    check: 'system',
    side: 'candidate',
    job: 'system',
    commit: plan.candidate,
    revision: plan.revision,
    run: 'local',
  }
  const execute = async (name, handler) => {
    const out = join(dir, name)
    mkdirSync(out)
    const result = await runSystem(plan, out, units.system, handler)
    writeSystemReports(out, base, result.shards)
    const reports = ['plain', 'managed'].map((key) => json(join(out, key, 'report.json')))
    return { result, reports, summary: summarizeSystem(plan, reports, { run: 'local' }) }
  }
  const blocked = await execute('blocked', async () => ({
    status: 1,
    blocked: true,
    reason: 'System 环境未就绪',
  }))
  assert.equal(blocked.summary.passed, false)
  assert.equal(blocked.summary.results.find((row) => row.name === '受管').status, 'blocked')
  assert.equal(blocked.summary.results.find((row) => row.name === '离线').status, 'passed')
  const complete = await execute('complete', async (selected, unit, file) => {
    assert.equal(selected.id, plan.id)
    assert.equal(unit.key, 'managed')
    writeFileSync(
      file,
      JSON.stringify({
        key: unit.key,
        status: 'passed',
        steps: [{ step: 'observed', status: 'passed' }],
      }),
    )
    return { status: 0, run: 'sys-' + 'a'.repeat(24), instanceId: 'fixture', cleanup: 'cleaned' }
  })
  assert.equal(complete.summary.passed, true)
  assert.equal(complete.result.status, 0)
  const [plain, local] = complete.reports
  for (const change of [
    { cleanup: 'pending' },
    { instanceId: '' },
    { seedRun: undefined },
    { seedRun: 'sys-' + 'a'.repeat(32) },
  ]) {
    assert.equal(
      summarizeSystem(plan, [plain, { ...local, ...change }], { run: 'local' }).passed,
      false,
    )
  }
  const changed = new Map(units.system)
  changed.set('managed', { ...changed.get('managed'), environment: undefined })
  const out = join(dir, 'changed')
  mkdirSync(out)
  const result = await runSystem(plan, out, changed, async () => {
    throw new Error('unexpected')
  })
  assert.equal(result.shards.find((item) => item.shard === 'managed').status, 1)
})

test('未知环境或未声明环境的 Seed 身份在发现阶段拒绝', (t) => {
  const { dir } = fixtures(t)
  for (const [index, metadata] of [
    "export const environment = 'remote'",
    "export const seedUsers = ['member']",
    "export const environment = 'local'; export const seedUsers = ['owner']",
    "export const environment = 'local'; export const seedUsers = ['member', 'member']",
  ].entries()) {
    const directory = join(dir, String(index))
    mkdirSync(directory)
    writeFileSync(
      join(directory, 'invalid.system.ts'),
      `
      export const key = 'invalid'
      export const steps = ['check']
      export async function run() {}
      ${metadata}
    `,
    )
    assert.throws(() => discoverSystem(directory), /无效 System 环境声明/)
  }
})

test('缺少监督身份时原生入口在准备 Seed 前拒绝受管用例', (t) => {
  const { dir, add } = fixtures(t)
  add('unbound', 'unbound', ['check'], "await step('check', () => {})")
  const unit = { ...discoverSystem(dir).get('unbound'), environment: 'local', seedUsers: [] }
  const file = join(dir, 'sample.json')
  const env = { ...process.env, SCENARIO_UNIT: JSON.stringify(unit), SCENARIO_SAMPLE: file }
  delete env.SCENARIO_SEED_RUN
  delete env.SCENARIO_INSTANCE_ID
  delete env.SCENARIO_HEAD
  const result = spawnSync(process.execPath, ['test', './scripts/scenarios/system.bun.ts'], {
    cwd: root,
    env,
    stdio: 'ignore',
  })
  assert.equal(result.status, 1)
  assert.deepEqual(json(file), {
    key: 'unbound',
    status: 'failed',
    steps: [],
    failure: { type: 'error', stage: 'environment' },
  })
})
