import assert from 'node:assert/strict'
import test from 'node:test'
import { setTimeout as delay } from 'node:timers/promises'

import {
  firstReads,
  loadCohorts,
  loadProfiles,
  loadTargetKeys,
  loadWindow,
  measureLoadProfiles,
} from './load.mjs'
import { digest } from './select.mjs'
import { summarizeLoad } from './summary.mjs'

test('预热排除在正式窗口外，限制并发并计算尾延迟', async () => {
  let active = 0
  let peak = 0
  let requests = 0
  const window = await loadWindow(
    async () => {
      requests++
      active++
      peak = Math.max(peak, active)
      await delay(2)
      active--
      return true
    },
    { concurrency: 2, seconds: 0.035, warmup: 2, minSamples: 2 },
  )
  assert.equal(peak, 2)
  assert.equal(window.status, 'collected')
  assert.equal(window.metrics.requests, requests - 2)
  assert.ok(window.metrics['p99-ms'] >= window.metrics['p50-ms'])
})

test('失败与样本不足均可独立观察', async () => {
  const options = { concurrency: 1, seconds: 0.015, warmup: 0, minSamples: 1000 }
  assert.equal(
    (
      await loadWindow(async () => {
        await delay(2)
        return false
      }, options)
    ).status,
    'execution-failed',
  )
  assert.equal(
    (
      await loadWindow(async () => {
        await delay(2)
        return true
      }, options)
    ).status,
    'insufficient-samples',
  )
  await assert.rejects(() => loadWindow(async () => false, { ...options, warmup: 1 }), /预热/)
})

test('首次读取只探测明确且互不重叠的文章，失败时保留采集状态', async () => {
  const spread = 'community.post.read-distributed'
  const hotspot = 'community.post.read-hotspot'
  const keys = [spread, hotspot]
  assert.throws(() => loadCohorts(keys, ['1', '2', '3', '4']), /数量/)
  assert.throws(() => loadCohorts(keys, ['1', '2', '3', '4', '5', '5']), /唯一性/)
  const cohorts = loadCohorts(keys, ['1', '2', '3', '4', '5', '6'])
  assert.deepEqual(cohorts.get(spread), ['1', '2', '3', '4', '5'])
  assert.deepEqual(cohorts.get(hotspot), ['6'])
  assert.equal(loadProfiles(spread)[0].cache, 'fresh-api')
  const reads = []
  const result = await firstReads(cohorts.get(spread), async (id) => {
    reads.push(id)
    return id !== '3'
  })
  assert.deepEqual(reads, ['1', '2', '3', '4', '5'])
  assert.equal(result.status, 'execution-failed')
  assert.equal(result.metrics.requests, 5)
  assert.equal(result.firstReadMs.length, 4)
  assert.equal(result.metrics['p95-ms'], undefined)
  assert.ok(Number.isFinite(result.metrics['mean-first-ms']))
})

test('两个目标的首次读全部结束后才开始任一目标的预热', async () => {
  const keys = ['community.post.read-distributed', 'community.post.read-hotspot']
  const cohorts = loadCohorts(keys, ['1', '2', '3', '4', '5', '6'])
  const events = []
  const request = async (id) => {
    events.push(id)
    return true
  }
  const samples = await measureLoadProfiles(cohorts, request, async (warmRequest, dimensions) => {
    events.push(`warm-${dimensions.concurrency}`)
    await warmRequest()
    return { status: 'collected', metrics: {} }
  })
  assert.deepEqual(events.slice(0, 6), ['1', '2', '3', '4', '5', '6'])
  assert.deepEqual(events.slice(6), ['warm-1', '1', 'warm-4', '2', 'warm-1', '6', 'warm-4', '6'])
  assert.deepEqual(
    samples.map(({ status }) => status),
    ['collected', 'collected'],
  )
})

test('定期窗口只对照同轮同口径样本，并保留两个独立窗口', () => {
  const selection = {
    version: 1,
    baseline: 'base',
    candidate: 'head',
    selected: { load: Object.fromEntries(loadTargetKeys.map((key) => [key, {}])) },
  }
  const plan = { ...selection, id: digest(selection) }
  const profile = (p95, dimensions) => ({
    dimensions,
    status: 'collected',
    metrics:
      dimensions.cache === 'fresh-api'
        ? { requests: 1, 'failure-rate': 0, 'mean-first-ms': p95 }
        : {
            requests: 234,
            'failure-rate': 0,
            'throughput-rps': 42,
            'p50-ms': p95,
            'p95-ms': p95,
            'p99-ms': p95,
          },
  })
  const report = (side, round, p95, document = 'shared') => {
    const samples = loadTargetKeys.map((key) => ({
      key,
      status: 'collected',
      document,
      profiles: loadProfiles(key).map((dimensions) => profile(p95, dimensions)),
    }))
    return {
      version: 1,
      check: 'load',
      side,
      round,
      run: 'local',
      status: 0,
      plan: plan.id,
      commit: plan[side],
      artifact: digest(samples),
      samples,
      measurement: 'measurement',
      toolchain: { runtime: 'bun' },
    }
  }
  const candidate1 = report('candidate', '1', 16)
  const candidate2 = report('candidate', '2', 18)
  const baseline1 = report('baseline', '1', 15)
  const baseline2 = report('baseline', '2', 14, 'different-field-selection')
  const run = (...reports) => summarizeLoad(plan, reports, { run: 'local' })
  const result = run(baseline2, baseline1, candidate1, candidate2)
  assert.deepEqual(result.errors, [])
  assert.deepEqual(
    result.windows[0].comparisons.find(({ dimensions }) => dimensions.cache === 'warm').metrics[
      'p95-ms'
    ],
    {
      before: 15,
      value: 16,
      delta: 1,
    },
  )
  assert.equal(result.windows[0].comparisons[0].metrics['mean-first-ms'].delta, 1)
  assert.equal(result.windows[0].comparisons[0].metrics['p95-ms'], undefined)
  assert.equal(result.windows[1].comparisons[0].status, 'incomparable')
  assert.equal(result.windows[1].comparisons[0].metrics['mean-first-ms'].before, null)
  assert.equal(run(candidate1, candidate2).windows[0].comparisons[0].reason, 'reference-missing')
  assert.notEqual(run(baseline1, candidate2).errors.length, 0)
  assert.match(run(baseline1, baseline1, candidate1, candidate2).errors[0], /重复结果/)
})

test('定期 Load 拒绝漏选单个目标、零目标和清单外目标', () => {
  const selection = (keys) => {
    const payload = {
      version: 1,
      selected: { load: Object.fromEntries(keys.map((key) => [key, {}])) },
    }
    return { ...payload, id: digest(payload) }
  }
  const run = (keys) => summarizeLoad(selection(keys), [], { run: 'local' })
  const [omitted, ...remaining] = loadTargetKeys
  const partial = run(remaining)
  assert.ok(partial.errors.some((error) => error.includes(omitted)))
  const empty = run([])
  assert.match(empty.errors[0], /计划与目标清单不符/)
  assert.ok(empty.errors.includes('候选 Load 窗口 1 缺失或失败'))
  assert.ok(empty.errors.includes('候选 Load 窗口 2 缺失或失败'))
  assert.match(run([...loadTargetKeys, 'unknown']).errors[0], /额外 unknown/)
})
