import test from 'node:test'
import assert from 'node:assert/strict'
import {select, identity} from './select.mjs'

const row = (file, params = null, env = 'test') => ({
  env, file: 'test/' + file + '_test.exs', module: 'Case', name: 'test read', params,
})
const a = row('a')
const sibling = row('a', {id: 1})
const otherEnv = row('a', null, 'ci')
const b = row('b')
const c = row('c')
const d = row('d')
const change = (path, ...nodes) => ({before:path, after:path, nodes, complete:true})
function fixture() {
  const tests = [a, sibling, otherEnv, b, c, d]
  const changes = [change('lib/a.ex', 'A/1', 'A/2'), change('lib/b.ex', 'B/1')]
  return {
    base:'base', head:'head', step:2, tests, changes,
    paths: changes.map(({before, after}) => ({before, after})),
    before:[['Middle', 'A/1'], ['Middle', 'Top'], ['Old', 'A/2']],
    after:[['Top', 'Middle'], ['New', 'B/1']],
    bindings:tests.map((test, i) => ({test, nodes:[['Top', 'Other', 'Other', 'New', 'Old', 'Other'][i]]})),
    history:{base:'base', step:1, complete:true, hits:[{test:a, nodes:['A/1']}]},
    proof:{inventory:true, patch:true, graph:true, bindings:true, contracts:true},
  }
}

test('跨版本路径及环，旧边和新边各自命中，历史未命中仍保留', () => {
  for (const strategy of ['static', 'dynamic', 'hybrid']) {
    const result = select({...fixture(), strategy})
    assert.equal(result.mode, 'precise')
    assert.deepEqual(result.selected, [a, sibling, b, c])
    assert.equal(result.first.length, strategy === 'static' ? 3 : 1)
    assert.deepEqual(result.reasons[identity(sibling)], ['whole-file'])
    assert.deepEqual(result.reasons[identity(a)],
      strategy === 'static' ? ['static:Top'] : ['dynamic:A/1', 'static:Top'])
  }
})

test('分别遍历两版再取并集会漏掉 Top，拒绝该预计算结果', () => {
  const input = fixture()
  const affected = ['A/1', 'A/2', 'B/1', 'Old', 'New', 'Middle']
  assert.deepEqual(select({...input, affected}).fallbacks, ['open-closure'])
  assert.deepEqual(select({...input, affected:[...affected,'Top']}), select(input))
})

test('整文件按环境隔离，参数按结构去重', () => {
  assert.equal(identity(row('a',{b:1,a:2})), identity(row('a',{a:2,b:1})))
  assert.notEqual(identity(a), identity(otherEnv))
  assert.notEqual(identity(a), identity(sibling))
  assert.throws(() => select({...fixture(), tests:[a,a]}), /duplicate/)
  assert.throws(() => identity({...a, params:undefined}), /params/)
})

test('共享、重命名、增删、测试和合同一起合并，保留全部理由', () => {
  const input = fixture()
  const extra = [
    {...change('lib/old.ex','Old','New'), after:'lib/new.ex'},
    {...change('lib/shared.ex','Shared'), before:null},
    {...change('lib/gone.ex','Gone'), after:null},
    {...change(a.file), before:null},
  ]
  input.paths.push(...extra)
  input.changes.push(...extra)
  input.before.push(['Top','Gone'])
  input.after.push(['Top','Shared'])
  input.required = [a,a]
  input.native = {base:'base',head:'head',complete:true, files:[b]}
  const result = select(input)
  assert.equal(result.mode, 'precise')
  assert.deepEqual(result.selected, [a,sibling,otherEnv,b,c])
  assert.deepEqual(result.reasons[identity(a)], ['changed:'+a.file,'dynamic:A/1','required','static:Top'])
  assert.deepEqual(result.reasons[identity(b)], ['native','static:New'])
  assert.ok(result.impacted.includes('Gone'))
})

test('不接受缺口、错环境、未来数据及已删除的测试身份', () => {
  for (const mutate of [
    x => x.changes.pop(), x => x.paths.pop(), x => x.bindings.pop(),
    x => x.changes[0].unknown = true, x => x.changes[0].nodes = [],
    x => x.proof.graph = false, x => x.proof.contracts = false,
    x => x.history.step = 2, x => x.history.step = 3, x => x.history.complete = false,
    x => x.history.base = 'wrong', x => delete x.history,
    x => x.history.hits[0].test = row('removed'), x => x.required = [row('wrong')],
    x => x.native = {base:'base',head:'stale',complete:true,files:[a]},
    x => x.after.push(['invalid']), x => x.changes[1].complete = false,
  ]) {
    const input = fixture()
    mutate(input)
    const result = select(input)
    assert.equal(result.mode, 'full', String(mutate))
    assert.deepEqual(result.selected, input.tests)
    assert.deepEqual(result.first, result.files)
  }
})

function scoped() {
  const input = fixture()
  input.changes[0].complete = false
  input.changes[0].scope = 'a'
  input.changes[1].scope = 'b'
  input.bindings[1].nodes = ['Sibling']
  input.scopes = [
    {id:'a', independent:true, nodes:['A/1','A/2','Old','Top','Middle','Sibling'], tests:[a,sibling,c]},
    {id:'b', independent:true, nodes:['B/1','New'], tests:[b]},
  ]
  return input
}

test('已证独立域局部回退，混合补丁仍选其他域命中', () => {
  const input = scoped()
  input.bindings[3].nodes = ['New']
  const result = select(input)
  assert.equal(result.mode, 'local')
  assert.deepEqual(result.selected, [a,sibling,b,c])
  assert.ok(result.reasons[identity(c)].includes('scope:a'))
  for (const mutate of [
    x => x.before.push(['New','Middle']), x => x.after.push(['Other','A/2']),
    x => x.scopes[0].tests.pop(), x => x.scopes[0].tests.splice(1,1),
    x => x.scopes[1].nodes.push('Top'), x => x.scopes[1].tests.push(a),
    x => x.history.hits.push({test:d,nodes:['Top']}), x => x.scopes[0].independent = false,
    x => x.changes[0].unknown = true, x => delete x.changes[1].scope,
  ]) {
    const invalid = scoped()
    mutate(invalid)
    assert.equal(select(invalid).mode, 'full', String(mutate))
  }
})

test('穷举三节点两版图与所有非空改动集合，独立布尔矩阵对照', () => {
  const names = ['A','B','C']
  const tests = names.map(name => row(name))
  const bindings = tests.map((test, i) => ({test, nodes:[names[i]]}))
  const possible = names.flatMap(from => names.filter(to => from !== to).map(to => [from,to]))
  const edges = Array.from({length:64}, (_, mask) => possible.filter((_, i) => mask & (1 << i)))
  let checked = 0
  for (const before of edges) {
    for (const after of edges) {
      const reach = names.map(from => names.map(to => from === to ||
        [...before, ...after].some(edge => edge[0] === from && edge[1] === to)))
      for (let k = 0; k < 3; k++) {
        for (let i = 0; i < 3; i++) {
          for (let j = 0; j < 3; j++) reach[i][j] ||= reach[i][k] && reach[k][j]
        }
      }
      for (let mask = 1; mask < 8; mask++) {
        const changes = names.filter((_, i) => mask & (1 << i)).map(name => change(name + '.ex', name))
        const paths = changes.map(({before, after}) => ({before, after}))
        const result = select({...fixture(), strategy:'static', tests, bindings, paths, changes, before, after})
        const expected = tests.filter((_, i) => reach[i].some((value, j) => value && (mask & (1 << j))))
        assert.equal(result.mode, 'precise')
        assert.deepEqual(result.selected, expected)
        checked++
      }
    }
  }
  assert.equal(checked, 28672)
})
