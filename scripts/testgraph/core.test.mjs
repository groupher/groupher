import { spawnSync } from 'node:child_process'
import { writeFileSync } from 'node:fs'
import { tempDir } from '../verification/test-fixtures.mjs'
import { join } from 'node:path'
import test from 'node:test'
import assert from 'node:assert/strict'
import { analyze, seal } from './core.mjs'
import { identity } from '../resolver-precision/multi/select.mjs'

const version = 'a'.repeat(64)
const item = (file, name = 'test read') => ({
  env: 'seed42',
  file,
  module: 'M',
  name,
  params: null,
})
const a = item('test/a_test.exs')
const b = item('test/b_test.exs')
const c = item('test/c_test.exs')
const sibling = item(a.file, 'test sibling')
const change = (node) => ({ before: node, after: node, nodes: [node], complete: true })
function fixture() {
  return {
    base: 'b'.repeat(64),
    head: 'c'.repeat(64),
    step: 1,
    paths: [change('A'), change('B')],
    changes: [change('A'), change('B')],
    tests: [a, sibling, b, c],
    before: [['X', 'A']],
    after: [
      ['Y', 'X'],
      ['Y', 'B'],
    ],
    bindings: [
      { test: a, nodes: ['Y', 'X'] },
      { test: sibling, nodes: ['S'] },
      { test: b, nodes: ['B'] },
      { test: c, nodes: ['C'] },
    ],
    required: [a],
    proof: { inventory: true, patch: true, graph: true, bindings: true, contracts: true },
  }
}
function run(input) {
  const envelope = seal(input, version)
  return analyze(envelope, envelope)
}

test('跨版本传播、共享命中、整文件展开与顺序无关', () => {
  const input = fixture()
  const result = run(input)
  assert.deepEqual(result.tests, [a, sibling, b])
  assert.deepEqual(result.reasons[identity(a)], ['required', 'static:X', 'static:Y'])
  assert.deepEqual(result.counts, { hits: 4, unique: 2, expanded: 3 })
  input.changes.reverse()
  assert.deepEqual(run(input).reasons, result.reasons)
})

test('动态只提供优先反馈，过期或归属不明时拒绝', () => {
  const input = fixture()
  input.history = { base: input.base, step: 0, complete: true, hits: [{ test: c, nodes: ['A'] }] }
  assert.deepEqual(run(input).priority, [{ env: c.env, file: c.file }])
  assert.deepEqual(run(input).tests, [a, sibling, b])
  input.history.complete = false
  assert.deepEqual(run(input).invalidations, ['history'])
  assert.deepEqual(run(input).priority, [])
  input.history.complete = true
  input.history.hits[0].test = { ...c, env: 'other' }
  assert.deepEqual(run(input).invalidations, ['history-identity'])
})

test('局部失效仅在独立边界内成立，跨域扩大', () => {
  const input = fixture()
  input.after.pop()
  input.changes[0].scope = 'left'
  input.changes[1].scope = 'right'
  input.changes[1].complete = false
  input.scopes = [
    { id: 'left', independent: true, nodes: ['A', 'X', 'Y', 'S'], tests: [a, sibling] },
    { id: 'right', independent: true, nodes: ['B'], tests: [b] },
  ]
  assert.deepEqual(run(input).invalidations, ['scope:right'])
  assert.deepEqual(run(input).unknown, [])
  input.after.push(['Y', 'B'])
  assert.deepEqual(run(input).unknown, ['cross-scope'])
  assert.deepEqual(run(input).tests, input.tests)
})

test('原生和两版 xref 合并，独立保留来源', () => {
  const input = fixture()
  input.native = { base: input.base, head: input.head, complete: true, files: [b] }
  input.xref = {
    before: { ...input.native, source: input.base, files: [c] },
    after: { ...input.native, source: input.head, files: [b, c] },
  }
  assert.deepEqual(run(input).reasons[identity(c)], ['xref:before', 'xref:after'])
  assert.deepEqual(run(input).reasons[identity(b)], ['static:B', 'native', 'xref:after'])
  input.xref.after.source = input.base
  assert.deepEqual(run(input).unknown, ['xref-version'])
})

test('拒绝过期、篡改、缺失和重复身份', () => {
  const input = fixture()
  const envelope = seal(input, version)
  assert.deepEqual(analyze(envelope, { ...envelope, version: input.base }).unknown, [
    'stale-evidence',
  ])
  envelope.input.tests.pop()
  assert.deepEqual(analyze(envelope, envelope).unknown, ['stale-evidence'])
  input.tests.push(a)
  assert.deepEqual(run(input).unknown, ['duplicate-identity'])
  input.tests.pop()
  input.changes.pop()
  assert.deepEqual(run(input).unknown, ['missing-change'])
  input.proof.inventory = false
  assert.deepEqual(run(input).unknown, ['proof-inventory'])
})

test('隔离进程对独立预期失配返回未知及非零退出', (t) => {
  const dir = tempDir(t, 'testgraph-cli-')
  const envelope = seal(fixture(), version)
  const path = join(dir, 'input.json')
  const expected = join(dir, 'expected.json')
  writeFileSync(path, JSON.stringify(envelope))
  const invoke = (digest) => {
    writeFileSync(expected, JSON.stringify({ schema: 1, version, digest }))
    const script = `
      import {readFileSync} from 'node:fs';
      import {analyze} from ${JSON.stringify(new URL('./core.mjs', import.meta.url).href)};
      const read = path => JSON.parse(readFileSync(path, 'utf8'));
      const result = analyze(read(process.argv[1]), read(process.argv[2]));
      console.log(JSON.stringify(result));
      if (result.unknown.length) process.exitCode = 2;
    `
    return spawnSync(process.execPath, ['--input-type=module', '-e', script, path, expected])
  }
  assert.equal(invoke(envelope.digest).status, 0)
  const result = invoke(version)
  assert.equal(result.status, 2)
  assert.deepEqual(JSON.parse(result.stdout).unknown, ['stale-evidence'])
})
