import assert from 'node:assert/strict'
import test from 'node:test'
import { digest } from '../scenarios/select.mjs'
import { browserEvidence } from './browser-evidence.mjs'
const input = () => {
  const value = {
    plan: {
      id: 'p',
      baseline: 'base',
      candidate: 'head',
      revision: 'head',
      selected: {
        e2e: {
          a: { source: 'a.ts:1' },
          b: { source: 'b.ts:1' },
        },
      },
    },
    report: {
      plan: 'p',
      commit: 'head',
      revision: 'head',
      mode: 'full',
      status: 0,
      workers: 2,
      durationMs: 9,
      samples: ['a', 'b'].map((key) => ({
        key,
        file: key + '.ts',
        status: 'passed',
        attempt: 0,
        durationMs: 6,
      })),
    },
    entries: [{ id: 'x', registry: 'comment.json', checks: { e2e: { tests: ['a', 'b'] } } }],
    sources: {
      'frontend/e2e/scenarios/a.ts': "import '../fixtures/x'",
      'frontend/e2e/fixtures/x.ts': '',
      'frontend/e2e/scenarios/b.ts': '',
    },
    files: ['frontend/e2e/fixtures/x.ts'],
  }
  value.report.artifact = digest(value.report.samples)
  value.discovery = {
    commit: 'head',
    tests: ['a', 'b'].map((key) => ({ key, source: key + '.ts:1' })),
  }
  value.discovery.artifact = digest(value.discovery.tests)
  return value
}

test('原生凭证、静态依赖和全量义务分列，累计时间不能冒充墙钟', () => {
  const result = browserEvidence(input())
  assert.deepEqual(result.shadow.staticHits, ['a'])
  assert.deepEqual(result.shadow.directSpecOnlyKeys, [])
  assert.deepEqual(result.shadow.specOnlyMissedPositiveDependencies, ['a'])
  assert.equal(result.native.cumulativeTestMs, 12)
  assert.equal(result.native.browserWallMs, 9)
  assert.equal(result.shadow.wallClockSavingsMs, null)
  assert.equal(result.safeExecution.count, 2)
})
test('未知动态输入和缺少映射仍全量，不能把零提示当成无影响', () => {
  const value = input()
  value.files = ['runtime/unknown-input.json']
  value.sources['frontend/e2e/scenarios/a.ts'] = 'import(runtimePath)'
  const result = browserEvidence(value)
  assert.deepEqual(result.shadow.hintKeys, [])
  assert.deepEqual(result.shadow.unknownFiles, value.files)
  assert.equal(result.safeExecution.count, 2)
  assert.ok(result.shadow.fallbackReasons.includes('incomplete-static-import-map'))
})
test('缺失、重复、失败、重试和版本漂移均拒绝签收', () => {
  for (const mutate of [
    (v) => {
      v.report.commit = 'other'
    },
    (v) => {
      v.entries[0].checks.e2e.tests.push('c')
    },
    (v) => {
      v.report.artifact = 'bad'
    },
    (v) => {
      v.report.samples.pop()
    },
    (v) => {
      v.report.samples[1] = { ...v.report.samples[0] }
    },
    (v) => {
      v.report.samples[0].attempt = 1
    },
    (v) => {
      v.report.samples[0].status = 'failed'
    },
  ]) {
    const value = input()
    mutate(value)
    assert.throws(() => browserEvidence(value))
  }
})

test('局部计划不缩小独立全量，双向缺失及无artifact拒收', () => {
  const value = input()
  delete value.plan.selected.e2e.b
  assert.equal(browserEvidence(value).safeExecution.count, 2)
  for (const mutate of [
    (v) => {
      delete v.discovery
    },
    (v) => {
      delete v.report.artifact
    },
    (v) => {
      v.discovery.tests.pop()
      v.discovery.artifact = digest(v.discovery.tests)
    },
    (v) => {
      v.discovery.tests.push({ key: 'c', source: 'c.ts:1' })
      v.discovery.artifact = digest(v.discovery.tests)
    },
  ]) {
    const bad = input()
    mutate(bad)
    assert.throws(() => browserEvidence(bad))
  }
})
