import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'

import { reconcile, select } from './backend-probe.mjs'

const files = Array.from({ length: 8 }, (_, i) => 'test/fixture_' + i + '_test.exs')
const target = 'GroupherServer.EventHub.transaction/2'
const identity = { commit: 'a'.repeat(40), run: '1', attempt: '2' }
const args = ['--exclude', 'skip_ci', '--max-cases', '8', '--max-failures', '1']

test('前后版本调用链合并，保留变更测试，拒绝未知消费者', () => {
  const input = {
    files,
    tests: [files[0]],
    before: [{ file: files[1], path: [target] }],
    current: [{ file: files[2], path: ['Consumer.run/1', target] }],
  }
  const result = select(input)
  assert.deepEqual(result.selected, files.slice(0, 3))
  assert.deepEqual(result.direct, files.slice(0, 2))
  assert.deepEqual(result.indirect, [files[2]])
  assert.throws(() => select({ ...input, files: [files[0], files[1]] }))
})

test('核销八个分片、同次执行范围和失败漏选，缺失证据拒绝签收', () => {
  const reports = files.map((file, i) => ({
    ...identity,
    args,
    partition: i + 1,
    database: 'groupher_server_test_' + (i + 1),
    suiteRunUs: 5,
    exit: 0,
    cases: [{ file, id: String(i), status: 'passed' }],
  }))
  const probe = {
    ...identity,
    args,
    database: 'groupher_server_testgraph_probe',
    suiteRunUs: 1,
    exit: 0,
    cases: structuredClone(reports[0].cases),
    plan: { head: identity.commit, selected: [files[0]] },
  }
  const compare = () => reconcile(probe, reports, files, identity)
  assert.equal(compare().complete, true)
  assert.equal(compare().missedFailures, null)
  reports[1].exit = 2
  reports[1].cases[0].status = 'failed'
  assert.equal(compare().complete, false)
  assert.deepEqual(compare().missedFailures, reports[1].cases)
  probe.cases[0].status = 'skipped'
  assert.equal(compare().diverged.length, 1)
  reports[1].attempt = '1'
  assert.throws(compare)
})

test('PR专项探针不再改变正式全量矩阵，所有执行采用独立核销', () => {
  const yaml = readFileSync('.github/workflows/backend-tests.yml', 'utf8')
  assert.doesNotMatch(
    yaml,
    /github.event.pull_request.number == 789|testgraph-probe-|testgraph-eventhub/,
  )
  assert.match(yaml, /name: Reconcile backend native coverage/)
  assert.match(yaml, /run: node scripts\/ci\/backend-reconcile.mjs/)
  assert.match(yaml, /pattern: backend-shard-\*\n/)
})

test('业务样本显式使用独立目标签名，保留捕获引用的间接调用路径', () => {
  const signature = 'GroupherServerWeb.GraphQL.PagiCost.for_offset/1'
  const input = {
    files,
    targets: [signature],
    tests: [],
    before: [],
    current: [{ file: files[2], path: ['Schema.complexity/0', signature] }],
  }
  const result = select(input)
  assert.deepEqual(result.selected, [files[2]])
  assert.deepEqual(result.indirect, [files[2]])
  assert.deepEqual(result.direct, [])
  assert.throws(() => select({ ...input, targets: [target] }))
})
