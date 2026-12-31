import assert from 'node:assert/strict'
import test from 'node:test'
import { shadowScope, shadowMetrics, comparePredictions } from './shadow-scope.mjs'
const file = 'test/groupher_server/messaging/delivery_test.exs'
const snapshot = { files: { [file]: 'hash' }, tests: [file] }

test('无 API 变更跳过；三域路径和直接改测有解释且确定性去重', () => {
  assert.equal(shadowScope({ changed: ['frontend/a.ts'], snapshot }).scan, false)
  const result = shadowScope({ changed: ['backend/api/' + file, 'backend/api/' + file], snapshot })
  assert.equal(result.scan, true)
  assert.deepEqual(result.domains, ['messaging'])
  assert.deepEqual(result.directFiles, [file])
  assert.deepEqual(result.unknown, [])
  const cross = shadowScope({
    changed: [
      'backend/api/lib/groupher_server/monitor/a.ex',
      'backend/api/lib/groupher_server/cms/interactions/a.ex',
    ],
    snapshot,
  })
  assert.deepEqual(cross.domains, ['interactions', 'monitor'])
  assert.ok(cross.reasons.includes('cross-domain-change'))
})

test('共享、未知、删除测试、缺清单或不安全路径扩大而非跳过', () => {
  for (const changed of [
    ['backend/api/lib/helper/a.ex'],
    ['backend/api/config/test.exs'],
    ['backend/api/test/groupher_server/messaging/deleted_test.exs'],
    ['../backend/api/lib/a.ex'],
  ]) {
    const result = shadowScope({ changed, snapshot })
    assert.equal(result.scan, true)
    assert.deepEqual(result.domains, ['interactions', 'messaging', 'monitor'])
    assert.ok(result.unknown.length)
  }
  assert.ok(
    shadowScope({ changed: ['backend/api/' + file] }).unknown.includes('missing-current-inventory'),
  )
})

test('分项保留结果、异常与累计，未测项不存在', () => {
  const { measure, times } = shadowMetrics()
  assert.equal(
    measure('scan', () => 7),
    7,
  )
  const first = times.scan
  measure('scan', () => 8)
  assert.ok(times.scan >= first)
  assert.throws(
    () =>
      measure('failed', () => {
        throw new Error('original')
      }),
    /original/,
  )
  assert.ok(Number.isFinite(times.failed))
  assert.equal(Object.hasOwn(times, 'unmeasured'), false)
  assert.throws(() => measure('__proto__', () => 1))
})

const prediction = () => ({
  runId: 'cold',
  head: 'head',
  version: 'tool',
  workspace: { baseCommit: 'base' },
  files: ['a', 'b'],
  requiredFiles: ['a'],
  reasons: ['reason'],
  unknown: ['gap'],
  scanMs: 300,
  analysis: {
    timings: { scan: 300 },
    scope: { domains: ['monitor'] },
    analyzerDigest: 'analyzer',
    baselineArchiveDigest: 'archive',
    cache: { baseline: 'miss', current: 'miss', binding: 'binding' },
  },
  domains: { monitor: { before: [{ analysisUs: 10, consumers: { a: [['A.read', 'B.read']] } }] } },
})

test('冷热对照忽略时间和缓存状态，集合顺序无关', () => {
  const cold = prediction()
  const hot = structuredClone(cold)
  hot.runId = 'hot'
  hot.scanMs = 1
  hot.analysis.timings.scan = 1
  hot.analysis.cache.baseline = 'hit'
  hot.analysis.cache.current = 'hit'
  hot.files.reverse()
  hot.domains.monitor.before[0].analysisUs = 2
  assert.deepEqual(comparePredictions(cold, hot), { equal: true, differences: [] })
})

test('合同、绑定、理由、漏项、重复和传播路径差异全部保留', () => {
  for (const change of [
    (p) => p.files.pop(),
    (p) => p.requiredFiles.push('missing'),
    (p) => p.reasons.push('new'),
    (p) => p.unknown.pop(),
    (p) => {
      p.head = 'other'
    },
    (p) => {
      p.workspace.baseCommit = 'other'
    },
    (p) => {
      p.analysis.cache.binding = 'other'
    },
    (p) => p.files.push('a'),
    (p) => {
      p.analysis.analyzerDigest = 'other'
    },
    (p) => {
      p.analysis.baselineArchiveDigest = 'other'
    },
    (p) => {
      p.analysis.scope.domains = ['messaging']
    },
    (p) => {
      p.analysis.cache.current = 'invalid'
    },
    (p) => p.domains.monitor.before[0].consumers.a[0].reverse(),
  ]) {
    const cold = prediction(),
      hot = prediction()
    change(hot)
    assert.equal(comparePredictions(cold, hot).equal, false)
    assert.ok(comparePredictions(cold, hot).differences.length)
  }
})

test('缺失预测不可作为冷热等价证明', () => {
  assert.equal(comparePredictions(null, null).equal, false)
  assert.equal(comparePredictions(undefined, prediction()).equal, false)
})
