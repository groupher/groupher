import { test } from 'node:test'
import assert from 'node:assert/strict'
import { collect, report } from './critical-path-report.mjs'

const at = (minute) => `2026-12-31T00:${String(minute).padStart(2, '0')}:00Z`
const attempt = (number, conclusion, start, end, jobs) => ({
  run: {
    id: 7,
    name: 'Backend',
    run_attempt: number,
    conclusion,
    status: 'completed',
    created_at: at(0),
    run_started_at: at(start),
    updated_at: at(end),
  },
  jobs,
})
const job = (name, start, end, conclusion = 'success', steps = []) => ({
  name,
  started_at: at(start),
  completed_at: at(end),
  conclusion,
  steps,
})

test('统计失败重跑、并行分片、取消整次成本，不相加作为墙钟', () => {
  const result = report({
    sha: 'abc',
    attempts: [
      attempt(1, 'failure', 1, 4, [
        job('partition 1/8', 2, 4, 'failure', [
          { name: 'Run tests', conclusion: 'failure', started_at: at(2), completed_at: at(4) },
        ]),
      ]),
      attempt(2, 'success', 5, 9, [job('partition 1/8', 6, 9), job('partition 2/8', 6, 8)]),
      {
        ...attempt(1, 'cancelled', 10, 13, [
          job('setup', 10, 11),
          job('partition 1/8', 11, 13, 'cancelled'),
        ]),
        run: { ...attempt(1, 'cancelled', 10, 13, []).run, id: 8 },
      },
    ],
  })
  assert.equal(result.workflows[0].firstTriggerToSuccessSecondsApprox, 540)
  assert.equal(result.workflows[0].runnerSeconds, 600)
  assert.equal(result.workflows[0].cancelledRunSeconds, 180)
  assert.equal(result.workflows[0].failedAttempts, 1)
  assert.equal(result.attempts[1].partitions.length, 2)
  assert.equal(result.attempts[0].jobs[0].startDelaySeconds, 60)
  assert.deepEqual(result.attempts[0].firstFailure, {
    job: 'partition 1/8',
    step: 'Run tests',
    startedAt: at(2),
  })
})

test('SQL 仅显示可见分段，缺失时间和运行中终态保持未知', () => {
  const data = attempt(1, null, 1, 9, [
    job('SQL comparison', 2, 8, null, [
      { name: 'Measure baseline', conclusion: 'success', started_at: at(2), completed_at: at(4) },
      { name: 'Measure candidate', conclusion: null, started_at: at(4), completed_at: null },
    ]),
  ])
  data.run.status = 'in_progress'
  const result = report({ sha: 'abc', attempts: [data] })
  assert.equal(result.attempts[0].wallSecondsApprox, null)
  assert.equal(result.attempts[0].sqlComparisons[0].elapsedSeconds, 120)
  assert.equal(result.attempts[0].sqlComparisons[1].elapsedSeconds, null)
  assert.equal(result.workflows[0].firstTriggerToSuccessSecondsApprox, null)
})

test('单次运行限制请求范围、保留全部 attempt 并拒绝 SHA 不匹配', () => {
  const sha = 'a'.repeat(40)
  const requests = []
  const read = (endpoint) => {
    requests.push(endpoint)
    if (endpoint.endsWith('/jobs?per_page=100')) return [{ jobs: [] }]
    return [{ id: 42, head_sha: sha, run_attempt: 2 }]
  }
  const input = collect('groupher/groupher', sha, '42', read)
  assert.equal(input.attempts.length, 2)
  assert.equal(requests.length, 5)
  assert.equal(
    requests.some((endpoint) => endpoint.includes('head_sha=')),
    false,
  )
  assert.throws(() => collect('groupher/groupher', 'b'.repeat(40), '42', read), /SHA/)
})

test('bundle baseline/candidate 不属于 SQL 对照', () => {
  const data = attempt(1, 'success', 1, 9, [
    job('Bundle comparison', 2, 8, 'success', [
      { name: 'Measure baseline', conclusion: 'success', started_at: at(2), completed_at: at(4) },
    ]),
  ])
  assert.deepEqual(report({ sha: 'abc', attempts: [data] }).attempts[0].sqlComparisons, [])
})
