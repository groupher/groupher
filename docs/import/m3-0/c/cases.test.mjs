import { test } from 'node:test'
import assert from 'node:assert/strict'

// 仅用稳定键和等价类表示已解析事实。数组是测试坐标，非传输格式。
const distinct = rows => new Set(rows.map(row => JSON.stringify(row))).size

test('Job 按操作者、社区、来源、命令隔离，目标键只在 Job 内唯一', () => {
  const start = ['u', 'home', 'manual', 'cmd']
  assert.equal(distinct([
    start, start, ['v', 'home', 'manual', 'cmd'], ['u', 'other', 'manual', 'cmd'],
    ['u', 'home', 'other', 'cmd'], ['u', 'home', 'manual', 'next'],
  ]), 5)
  assert.equal(distinct([['J', 'desktop'], ['J', 'desktop'], ['K', 'desktop']]), 2)
  for (const [existing, fresh, valid] of [
    ['desktop', null, true], [null, 'create-cloud', true],
    ['desktop', 'create-cloud', false], [null, null, false],
  ]) {
    assert.equal(Boolean(existing) !== Boolean(fresh), valid)
  }
})

test('同名 intro、同目标多源与跨社区映射', () => {
  // 同标题、同文件名、同 nodeKey，两个来源集合合入目标 X。
  const pages = [
    ['home', 'X', 'manual', 'desktop', 'intro', 'a'],
    ['home', 'X', 'manual', 'cloud', 'intro', 'b'],
    ['home', 'Y', 'manual', 'desktop', 'intro', 'a'],
    ['other', 'X', 'manual', 'desktop', 'intro', 'a'],
    ['home', 'X', 'other', 'desktop', 'intro', 'a'],
  ]
  const replay = [...pages, pages[0]]
  assert.equal(distinct(replay.map(row => row.slice(2, 5))), 3)
  assert.equal(distinct(replay.map(row => [row[2], row[5]])), 3)
  assert.equal(distinct(replay.map(row => row.slice(0, 4))), 5)
  assert.equal(distinct(replay.map(row => row.slice(0, 5))), 5)
  assert.equal(distinct(replay.map(([community, target, source, , , content]) =>
    [community, target, source, content])), 5)
})

test('显式共享只处理一次正文，独立副本各有身份', () => {
  const prefix = ['J', 1, 'U']
  // A 组 B 包的四个正式 Page。Link 和 Pin 不产生额外正文。
  const pages = [
    ['desktop', 'intro', 'desktop-intro'],
    ['desktop', 'setup', 'setup'],
    ['cloud', 'intro', 'cloud-intro'],
    ['cloud', 'setup', 'setup'],
  ]
  const operations = pages.map(([target, node, content]) => ({
    navigation: [...prefix, target, 'manual', target, node, 'create_document'],
    body: [...prefix, 'manual', content],
    mapping: ['home', target, 'manual', content],
  }))
  const setup = operations.filter(operation => operation.body.at(-1) === 'setup')
  const intro = operations.filter(operation => operation.navigation.at(-2) === 'intro')
  assert.equal(distinct(intro.map(operation => operation.body)), 2)
  assert.equal(distinct(setup.map(operation => operation.navigation)), 2)
  assert.equal(distinct(setup.map(operation => operation.mapping)), 2)
  assert.equal(distinct(setup.map(operation => operation.body)), 1)
  assert.equal(distinct(operations.map(operation => operation.body)), 3)
  const shared = setup[0].body
  assert.equal(distinct([shared, [...prefix, 'manual', 'setup-copy']]), 2)
  assert.equal(distinct([shared, ['J', 2, 'U', 'manual', 'setup'],
    ['J', 1, 'V', 'manual', 'setup'], ['K', 1, 'U', 'manual', 'setup']]), 4)
})

test('同一 Article 合并决定，异文阻止确认', () => {
  for (const [second, expected] of [['A', '一次写入'], ['B', '冲突']]) {
    const writes = [['manual', 'article1', 'A'], ['other', 'article1', second]]
    const versions = writes.filter(row => row[1] === 'article1').map(row => row[2])
    assert.equal(new Set(versions).size === 1 ? '一次写入' : '冲突', expected)
  }
})

// 先按实际目标归并。仅对已解析的硬边求无向闭包。
function components(rows, edges) {
  const targets = new Map(rows)
  const remaining = new Set(targets.values())
  const groups = []
  for (const root of remaining) {
    const group = new Set([root])
    for (const target of group) {
      remaining.delete(target)
      for (const [from, to, reason] of edges) {
        if (reason === '已存在且可独立校验') continue
        if (targets.get(from) === target) group.add(targets.get(to))
        if (targets.get(to) === target) group.add(targets.get(from))
      }
    }
    groups.push([...group].sort())
  }
  return groups.sort()
}

const rows = [['desktop', 'D'], ['cloud', 'C'], ['sdk', 'S']]
const shared = ['desktop', 'cloud', '共享写入']
const soft = ['sdk', 'desktop', '已存在且可独立校验']
const separate = [['C'], ['D'], ['S']]
const paired = [['C', 'D'], ['S']]

test('孤点、软引用、共享写入、资源、新节点与双向链接', () => {
  const link = ['cloud', 'desktop', '新节点']
  for (const [edges, expected] of [
    [[], separate], [[soft], separate], [[shared, soft], paired],
    [[['cloud', 'desktop', '必须同时生效的资源']], paired],
    [[link], paired], [[link, ['desktop', 'cloud', '新节点']], paired],
  ]) {
    assert.deepEqual(components(rows, edges), expected)
    assert.deepEqual(components([...rows].reverse(), [...edges].reverse()), expected)
  }
})

test('多源合并后硬边传递，跳过失败项后重新规划', () => {
  const merged = [...rows, ['guide', 'C'], ['extra', 'E']]
  const edges = [shared, ['guide', 'extra', '新节点'], soft]
  assert.deepEqual(components(merged, edges), [['C', 'D', 'E'], ['S']])
  // S 已成功，跳过 cloud，guide 仍指向 C。D 保留独立正式位置。
  const remaining = merged.filter(([source]) => !['sdk', 'cloud'].includes(source))
  assert.deepEqual(components(remaining, [edges[1]]), [['C', 'E'], ['D']])
})

test('缺失引用阻止确认，软引用失效时仅回滚受影响单元', () => {
  const selected = new Set(['desktop/intro', 'cloud/intro'])
  const references = ['desktop/intro', 'sdk/intro']
  assert.deepEqual(references.filter(ref => !selected.has(ref)), ['sdk/intro'])
  assert.equal(references.every(ref => selected.has(ref)), false)
  assert.deepEqual(components(rows, [soft]), separate)
  const committed = new Set(['D', 'C'])
  const referenceStillValid = false
  if (referenceStillValid) committed.add('S')
  assert.deepEqual([...committed], ['D', 'C'])
})

test('Cloud 写入失败、重试及丢响应，SDK 只提交一次', () => {
  const committed = new Map()
  function apply(unit, failCloud = false) {
    if (committed.has(unit)) return committed.get(unit)
    const changes = unit === 'S'
      ? ['D:sdk', 'tree:S', 'mapping:S', 'base:S', 'receipt:S']
      : ['D:setup', 'tree:D', 'mapping:D', 'base:D', 'collection:C',
        'tree:C', 'mapping:C', 'base:C', 'receipt:CD']
    const pending = []
    for (const change of changes) {
      if (failCloud && change === 'tree:C') return null
      pending.push(change)
    }
    committed.set(unit, pending)
    return pending
  }
  const sdk = apply('S')
  assert.equal(apply('CD', true), null)
  assert.deepEqual([...committed.keys()], ['S'])
  const result = apply('CD')
  assert.equal(apply('CD'), result)
  assert.equal(apply('S'), sdk)
  assert.deepEqual([...committed.values()].flat(), [
    'D:sdk', 'tree:S', 'mapping:S', 'base:S', 'receipt:S',
    'D:setup', 'tree:D', 'mapping:D', 'base:D', 'collection:C',
    'tree:C', 'mapping:C', 'base:C', 'receipt:CD',
  ])
})

test('同项同摘要重送不计数，异摘要拒绝，旧尝试无写资格', () => {
  const staged = new Map()
  const key = JSON.stringify(['J', 1, 'U', 'manual', 'setup'])
  function stage(attempt, digest) {
    if (attempt !== 2) return '失效'
    if (staged.has(key)) return staged.get(key) === digest ? '重放' : '冲突'
    staged.set(key, digest)
    return '新增'
  }
  assert.equal(stage(1, 'A'), '失效')
  assert.equal(stage(2, 'A'), '新增')
  assert.equal(stage(2, 'A'), '重放')
  assert.equal(stage(2, 'B'), '冲突')
  assert.equal(stage(1, 'B'), '失效')
  assert.deepEqual([...staged.values()], ['A'])
})

function compare(base, source, local) {
  if (!base || !local) return '人工确认'
  if (!source) return '撤下候选'
  if (source === base) return local === base ? '跳过' : '保留本地'
  if (local === base) return '更新候选'
  return source === local ? '只推进基线' : '冲突'
}

test('正文与导航分别三方比较，预览只给决定', () => {
  for (const [base, source, local, decision] of [
    ['A', 'A', 'A', '跳过'],
    ['A', 'B', 'A', '更新候选'],
    ['A', 'A', 'L', '保留本地'],
    ['A', 'B', 'B', '只推进基线'],
    ['A', 'B', 'L', '冲突'],
    ['A', null, 'L', '撤下候选'],
    [null, 'B', 'L', '人工确认'],
    ['A', 'B', null, '人工确认'],
  ]) {
    assert.equal(compare(base, source, local), decision)
  }
  assert.equal(compare('body', 'body', 'body'), '跳过')
  assert.equal(compare('old-parent', 'new-parent', 'old-parent'), '更新候选')
  const cleanedDraft = { D: null, editableBase: 'A' }
  assert.equal(compare('A', 'A', cleanedDraft.D ?? cleanedDraft.editableBase), '跳过')
  assert.equal(compare('A', 'A', 'B'), '保留本地')
})

test('保留本地或提交失败保留 A，成功同步或等价提交才推进 B', () => {
  for (const [local, choice, committed, expected, next] of [
    ['L', '保留本地', true, ['A', 'L'], '冲突'],
    ['A', '采用来源', false, ['A', 'A'], '更新候选'],
    ['A', '采用来源', true, ['B', 'B'], '跳过'],
    ['B', '核实等价', false, ['A', 'B'], '只推进基线'],
    ['B', '核实等价', true, ['B', 'B'], '跳过'],
  ]) {
    const state = { base: 'A', local }
    const decision = compare(state.base, 'B', state.local)
    if (committed && choice === '采用来源' && decision === '更新候选') {
      state.local = 'B'
      state.base = 'B'
    }
    if (committed && choice === '核实等价' && decision === '只推进基线') {
      state.base = 'B'
    }
    assert.deepEqual([state.base, state.local], expected)
    assert.equal(compare(state.base, 'B', state.local), next)
  }
})

test('保留 B 后仅完全相同且仍有权时免提示，C 仍对 A 比较', () => {
  const saved = ['manual', 'B', 'L', 'A', 'mapping1', 'codec1', 'audience1']
  const reuse = (current, allowed) => allowed && current.length === saved.length &&
    saved.every((value, i) => current[i] === value)
  assert.equal(reuse([], true), false)
  assert.equal(reuse(saved.slice(0, -1), true), false)
  assert.equal(reuse([...saved, 'extra'], true), false)
  assert.equal(reuse([...saved], true), true)
  assert.equal(reuse(saved, false), false)
  for (const index of saved.keys()) {
    const changed = [...saved]
    changed[index] = 'changed'
    assert.equal(reuse(changed, true), false)
  }
  assert.equal(compare(saved[3], 'C', saved[2]), '冲突')
})

test('仅改 D，旧 Q 发布保留 V4，相关前提漂移时零写入', () => {
  const before = { P: 'V1', Q: 'V2', D: 'V3', revision: 3, id: 'draft',
    reference: true, authorized: true, audience: 'team', mapping: 1 }
  function apply(current) {
    const valid = Object.keys(before).every(key => key === 'Q' || before[key] === current[key])
    return valid ? { ...current, D: 'V4', revision: 4 } : current
  }
  const after = apply(before)
  assert.deepEqual(after, { ...before, D: 'V4', revision: 4 })
  assert.equal(apply({ ...before, Q: 'other' }).D, 'V4')
  const published = { ...after, P: after.Q }
  assert.deepEqual([published.P, published.D], ['V2', 'V4'])
  for (const change of [
    { P: 'V2' }, { D: null }, { id: 'new' }, { revision: 4 },
    { reference: false }, { authorized: false }, { audience: 'public' }, { mapping: 2 },
  ]) {
    const current = { ...before, ...change }
    assert.equal(apply(current), current)
  }
})

test('确认绑定原计划与决定，改选换版后旧回调失效', () => {
  const frozen = ['J', 1, 'U', 'dataset-A', 'desktop', '采用来源']
  const accepts = input => input.length === frozen.length &&
    input.every((value, index) => value === frozen[index])
  assert.equal(accepts([...frozen]), true)
  for (const index of frozen.keys()) {
    const changed = [...frozen]
    changed[index] = 'changed'
    assert.equal(accepts(changed), false)
  }
  const currentRevision = 2
  assert.equal(frozen[1] === currentRevision, false)
})

test('同包同目标复导零新增，其他目标独立创建', () => {
  const articles = new Set()
  const nodes = new Set()
  const mappings = new Set()
  function importPage(community, target) {
    const key = [community, target, 'manual']
    const content = JSON.stringify([...key, 'setup'])
    const node = JSON.stringify([...key, 'desktop', 'intro'])
    const previous = [articles.size, nodes.size, mappings.size]
    articles.add(content)
    nodes.add(node)
    mappings.add(content)
    return [articles.size, nodes.size, mappings.size].map((size, index) => size - previous[index])
  }
  assert.deepEqual(importPage('home', 'D'), [1, 1, 1])
  assert.deepEqual(importPage('home', 'D'), [0, 0, 0])
  assert.deepEqual(importPage('home', 'C'), [1, 1, 1])
  assert.deepEqual(importPage('other', 'D'), [1, 1, 1])
})
