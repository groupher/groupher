import assert from 'node:assert/strict'
import { test } from 'node:test'
import { audit, review } from './ci-timing.mjs'

const inventory = [
  'dev/seed/__test__/seed_test.exs',
  'dev/seed/cases/__test__/case_test.exs',
  ...Array.from({ length: 14 }, (_, i) => 'test/example/' + i + '_test.exs'),
].sort()

function sample(run = 1) {
  const commit = String(run).repeat(40)
  const reports = Array.from({ length: 8 }, (_, i) => ({
    run: String(run),
    attempt: '1',
    commit,
    partition: i + 1,
    suiteRunUs: 30,
    files: inventory
      .filter((_, index) => index % 8 === i)
      .map((file) => ({
        file,
        passed: 1,
        skipped: 0,
        excluded: 0,
        durationUs: i + 1,
      })),
  }))
  return { run, attempt: 1, commit, inventory, reports }
}

test('核对八片的原生排序、测试路径与状态，分开累计耗时和墙钟', () => {
  const result = audit(sample())
  assert.deepEqual(result.expected, inventory)
  assert.deepEqual(result.totals, { passed: 16, skipped: 0, excluded: 0 })
  assert.equal(result.native.at(-1).cumulativeUs, 16)
  assert.equal(result.native.at(-1).suiteRunUs, 30)
})

test('拒绝错片、重复、缺失、身份漂移、越界和非法耗时', () => {
  for (const mutate of [
    (s) => s.reports.pop(),
    (s) => s.reports[0].files.pop(),
    (s) => s.reports[0].files.push(s.reports[1].files[0]),
    (s) => s.reports[0].files.reverse().push(s.reports[0].files[0]),
    (s) => {
      s.reports[0].partition = 2
    },
    (s) => {
      s.reports[0].attempt = '2'
    },
    (s) => {
      s.reports[0].run = '2'
    },
    (s) => {
      s.reports[0].commit = 'a'.repeat(40)
    },
    (s) => {
      s.reports[0].files[0].durationUs = -1
    },
    (s) => {
      s.reports[0].files[0].passed = 0
    },
    (s) => {
      s.inventory = [...inventory, 'test/performance/interaction_a0/ignored_test.exs']
    },
    (s) => {
      const [first, second] = s.reports
      ;[first.files, second.files] = [second.files, first.files]
    },
  ]) {
    const input = sample()
    mutate(input)
    assert.throws(() => audit(input))
  }
})

test('历史排程独立于候选时长，选择提示和未命中均保留全量义务', () => {
  const history = audit(sample())
  const current = audit(sample(2))
  const changed = ['test/example/1_test.exs', 'lib/example/2.ex', 'lib/shared.ex']
  const result = review(history, current, changed)
  assert(result.feedbackOnly && result.requiresFull)
  assert.equal(result.selection.dependencyCoverage, 'unknown')
  assert.deepEqual(result.selection.hints, ['test/example/1_test.exs', 'test/example/2_test.exs'])
  assert.equal(result.selection.omittedCount, 14)
  assert.deepEqual(result.replay.flatMap((s) => s.files).sort(), inventory)
  assert.deepEqual(result.peakCumulativeUs, { native: 16, replay: 9 })
  const weights = new Map(current.times)
  weights.set(inventory[0], 200)
  const changedCosts = review(history, { ...current, times: weights }, [])
  assert.deepEqual(
    changedCosts.replay.map((s) => s.files),
    result.replay.map((s) => s.files),
  )
  assert.equal(changedCosts.selection.omittedCount, inventory.length)
  assert.throws(() => review(history, history, []))
  assert.throws(() => review(history, { ...current, expected: inventory.slice(1) }, []))
})
