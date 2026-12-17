import { registryInventory } from './registry.mjs'
import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

import { discover, inventory } from './validate.mjs'

const entry = (id, ...tests) => ({ id, checks: { e2e: { tests } } })
const sample = (...keys) => ({ source: 'a.live.spec.ts:1', title: 'read', keys })
const tests = [sample('list'), sample('detail')]
const up = entry('post.upvote', 'list', 'detail')
const undo = entry('post.undo-upvote', 'list', 'detail')

test('原生发现区分同文件用例，改名和移动文件不改变绑定', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'scenario-discovery-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const config = join(dir, 'playwright.config.cjs')
  writeFileSync(config, "module.exports = {testMatch:'**/*.live.spec.cjs'}")
  const file = join(dir, 'votes.live.spec.cjs')
  const playwright = createRequire(import.meta.url).resolve('@playwright/test')
  const spec = (title) => `
    const {test} = require(${JSON.stringify(playwright)})
    test('list',{annotation:{type:'e2e-key',description:'list'}},()=>{})
    test.describe('nested',()=>{
      test('${title}',{annotation:{type:'e2e-key',description:'detail'}},()=>{})
    })
  `
  const check = () => {
    const { rows, errors } = inventory(discover(config), [up])
    assert.deepEqual(errors, [])
    assert.deepEqual(rows.map((row) => row.key).sort(), ['detail', 'list'])
    return rows.find((row) => row.key === 'detail')
  }
  writeFileSync(file, spec('old'))
  const before = check()
  mkdirSync(join(dir, 'nested'))
  const moved = join(dir, 'nested', 'new.live.spec.cjs')
  renameSync(file, moved)
  writeFileSync(moved, spec('new'))
  const after = check()
  assert.notEqual(before.title, after.title)
  assert.notEqual(before.source, after.source)
  assert.deepEqual(before.scenarios, after.scenarios)
})

test('多对多引用合法，删除一个引用不影响其他绑定', () => {
  const both = inventory(tests, [up, undo])
  assert.deepEqual(both.errors, [])
  for (const row of both.rows) assert.deepEqual(row.scenarios, [up.id, undo.id])
  const partial = inventory(tests, [up, entry(undo.id, 'detail')])
  assert.deepEqual(partial.errors, [])
  assert.deepEqual(
    partial.rows.map((row) => row.scenarios),
    [[up.id], [up.id, undo.id]],
  )
})

for (const [error, discovered, entries] of [
  ['重复业务 ID', tests, [up, up]],
  ['重复执行键', [...tests, sample('list')], [up]],
  ['悬空引用', [sample('list')], [up, undo]],
  ['未登记用例', tests, [entry('post.upvote', 'list')]],
  ['重复引用', tests, [entry('post.upvote', 'list', 'list', 'detail')]],
  ['缺少 E2E 引用', tests, [entry('post.upvote')]],
  ['未发现全栈', [], []],
  ['有且仅有一个', [sample()], []],
  ['有且仅有一个有效的 e2e-key', [sample('a', 'b')], []],
]) {
  test(`拒绝${error}`, () => {
    const { errors } = inventory(discovered, entries)
    assert.ok(
      errors.some((message) => message.includes(error)),
      errors.join('\n'),
    )
  })
}

test('清单要求的浏览器步骤不能随原生注解一起消失', () => {
  const native = { sql: new Map(), bundle: new Map(), load: new Map() }
  const entries = [{ id: 'post.upvote', checks: { e2e: { tests: ['vote'] } } }]
  const cases = [{ key: 'vote', keys: ['vote'], source: 'vote.live.spec.ts:1' }]
  const browserSteps = { vote: ['post.upvote'] }
  assert.match(
    registryInventory(cases, entries, native, browserSteps).errors.join(),
    /scenario-step 注解/,
  )
  const checked = registryInventory(
    [{ ...cases[0], steps: ['post.upvote'] }],
    entries,
    native,
    browserSteps,
  )
  assert.deepEqual(checked.errors, [])
  assert.deepEqual(checked.units.e2e.get('vote').requiredSteps, ['post.upvote'])
})
