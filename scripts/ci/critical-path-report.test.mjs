import assert from 'node:assert/strict'
import { test } from 'node:test'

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
  runner_id: 42,
  started_at: start === null ? null : at(start),
  completed_at: end === null ? null : at(end),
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
    completedAt: at(4),
  })
})

test('SQL 仅显示可见分段，缺失时间和运行中终态保持未知', () => {
  const data = attempt(1, null, 1, 9, [
    job('SQL comparison', 2, 8, null, [
      {
        name: 'Measure baseline when supported',
        conclusion: 'success',
        started_at: at(2),
        completed_at: at(4),
      },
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
    return [{ id: 42, head_sha: sha, run_attempt: endpoint.endsWith('/1') ? 1 : 2 }]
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
      {
        name: 'Measure baseline when supported',
        conclusion: 'success',
        started_at: at(2),
        completed_at: at(4),
      },
    ]),
  ])
  assert.deepEqual(report({ sha: 'abc', attempts: [data] }).attempts[0].sqlComparisons, [])
})

test('首次成功之后再次成功重跑不延长签收时间，仍累计全部运行成本', () => {
  const result = report({
    sha: 'abc',
    attempts: [
      attempt(3, 'success', 12, 15, [job('partition 1/8', 12, 15)]),
      attempt(1, 'failure', 1, 4, [job('partition 1/8', 1, 4, 'failure')]),
      attempt(2, 'success', 5, 9, [job('partition 1/8', 5, 9)]),
    ],
  })
  assert.equal(result.workflows[0].firstTriggerToSuccessSecondsApprox, 540)
  assert.equal(result.workflows[0].runnerSeconds, 600)
  assert.equal(result.workflows[0].attempts, 3)
})

test('SQL 分段只统计真实测量，排除恢复和保存 baseline 缓存步骤', () => {
  const data = attempt(1, 'success', 1, 15, [
    job('SQL comparison', 1, 15, 'success', [
      {
        name: 'Cache baseline Mix dependencies independently',
        started_at: at(1),
        completed_at: at(2),
      },
      { name: 'Measure baseline when supported', started_at: at(2), completed_at: at(6) },
      { name: 'Measure candidate', started_at: at(6), completed_at: at(9) },
      {
        name: 'Post Cache baseline Mix dependencies independently',
        started_at: at(9),
        completed_at: at(15),
      },
    ]),
  ])
  const comparisons = report({ sha: 'abc', attempts: [data] }).attempts[0].sqlComparisons
  assert.deepEqual(
    comparisons.map(({ name, elapsedSeconds }) => [name, elapsedSeconds]),
    [
      ['Measure baseline when supported', 240],
      ['Measure candidate', 180],
    ],
  )
})

test('首个失败取最早结束而非最早开始的失败步骤', () => {
  const data = attempt(1, 'failure', 1, 15, [
    job('parallel', 1, 15, 'failure', [
      { name: 'Long failure', conclusion: 'failure', started_at: at(1), completed_at: at(15) },
      { name: 'First failure', conclusion: 'failure', started_at: at(5), completed_at: at(7) },
    ]),
  ])
  const result = report({ sha: 'abc', attempts: [data] }).attempts[0]
  assert.deepEqual(result.firstFailure, {
    job: 'parallel',
    step: 'First failure',
    completedAt: at(7),
  })
  assert.equal(result.failureTimingUnknown, false)
  data.jobs[0].steps[0].completed_at = null
  const unknown = report({ sha: 'abc', attempts: [data] }).attempts[0]
  assert.equal(unknown.firstFailure, null)
  assert.equal(unknown.failureTimingUnknown, true)
  assert.equal(unknown.failedSteps.length, 2)
})

test('校验后的大写 SHA 规范为小写后再请求与匹配', () => {
  const sha = 'abcdef1234'.repeat(4)
  const paths = []
  const read = (path) => {
    paths.push(path)
    if (path.includes('head_sha='))
      return [{ workflow_runs: [{ id: 42, head_sha: sha, run_attempt: 1 }] }]
    if (path.includes('/jobs?')) return [{ jobs: [] }]
    return [{ head_sha: sha, id: 42, run_attempt: 1 }]
  }
  assert.equal(collect('groupher/groupher', sha.toUpperCase(), undefined, read).sha, sha)
  assert.ok(paths[0].includes(`head_sha=${sha}`))
})

test('部分重跑沿用的 Job 保留证据但不重复计入执行和取消成本', () => {
  const original = { ...job('setup', 1, 2), id: 101, run_attempt: 1 }
  const carriedOver = { ...original, id: 201, run_attempt: 2 }
  const rerun = { ...job('tests', 5, 7, 'cancelled'), id: 202, run_attempt: 2 }
  const result = report({
    sha: 'abc',
    attempts: [
      attempt(1, 'failure', 1, 4, [original, job('tests', 2, 4, 'failure')]),
      attempt(2, 'cancelled', 5, 7, [carriedOver, rerun]),
    ],
  })
  assert.equal(result.workflows[0].runnerSeconds, 300)
  assert.equal(result.workflows[0].cancelledRunSeconds, 120)
  assert.equal(result.attempts[0].jobs[0].carriedOver, false)
  assert.equal(result.attempts[1].jobs[0].carriedOver, true)
  assert.equal(result.attempts[1].jobs[0].elapsedSeconds, 60)
  assert.equal(result.attempts[1].jobs[1].carriedOver, false)
  assert.equal(result.attempts[1].jobs.length, 2)
})

test('首次 attempt 的 Job 时间早于运行时间也不按沿用任务扣除', () => {
  const result = report({
    sha: 'abc',
    attempts: [attempt(1, 'cancelled', 1, 3, [job('setup', 0, 2)])],
  })
  assert.equal(result.attempts[0].jobs[0].carriedOver, false)
  assert.equal(result.workflows[0].runnerSeconds, 120)
  assert.equal(result.workflows[0].cancelledRunSeconds, 120)
})

test('按 attempt 区分等待与执行，同秒交接不重复占槽，缺失时间显式保留', () => {
  const data = attempt(1, 'success', 1, 8, [
    { ...job('setup', 2, 4), created_at: at(1) },
    job('tests', 4, 7),
    job('lint', 5, 7),
    job('missing', 6, null),
  ])
  const result = report({ sha: 'abc', attempts: [data] })
  const [run] = result.attempts
  assert.equal(run.jobs[0].waitSeconds, 60)
  assert.equal(run.jobs[1].waitSeconds, null)
  assert.equal(run.jobs[3].completedAt, null)
  assert.deepEqual(run.usage, { runnerSeconds: 420, peak: 2, missing: 1, unassigned: 0 })
  assert.deepEqual(result.usage, run.usage)
  assert.deepEqual(
    run.lastJobs.map((job) => job.name),
    ['tests', 'lint'],
  )
  assert.equal(run.overlap, null)
})

test('仅按实际交叠区间统计其他 PR 和同 PR 旧 SHA，缺失身份单列', () => {
  const sample = (id, pr, sha, created, jobs) => {
    const data = attempt(1, 'success', created, 10, jobs)
    Object.assign(data.run, {
      id,
      event: 'pull_request',
      pull_requests: pr ? [{ number: pr }] : [],
      head_sha: sha,
      created_at: at(created),
    })
    return data
  }
  const target = sample(1, 789, 'abc', 4, [job('test', 6, 9)])
  const input = {
    sha: 'abc',
    attempts: [target],
    context: [
      sample(2, 789, 'old', 1, [job('old', 2, 5)]),
      sample(3, 792, 'other', 3, [
        job('other', 7, 12),
        job('missing end', 8, null),
        job('missing start', null, 6),
        job('ends at start', null, 4),
        job('starts at end', 9, null),
        { ...job('created after end', null, null), created_at: at(10) },
        { ...job('unassigned before', 1, 4), runner_id: null },
        { ...job('unassigned after', 9, 12), runner_id: 0 },
        { ...job('unassigned inside', 5, 7), runner_id: null },
      ]),
      sample(4, 789, 'new', 6, [job('new', 7, 9)]),
      sample(5, null, 'unknown', 3, []),
      sample(6, 789, 'abc', 4, [job('sibling workflow', 5, 8)]),
    ],
  }
  assert.deepEqual(report(input).attempts[0].overlap, {
    otherPR: { runnerSeconds: 120, peak: 1, missing: 2, unassigned: 1 },
    olderSHA: { runnerSeconds: 60, peak: 1, missing: 0, unassigned: 0 },
    unknownAttempts: 1,
  })
  assert.throws(() => report({ ...input, context: [target] }), /重复采样/)
})

test('重跑只计启动至最后 Job 完成，旧 SHA 按首次创建判断，无分配不计资源', () => {
  const first = attempt(1, 'failure', 1, 3, [job('first', 1, 2)])
  const retry = attempt(2, 'success', 10, 20, [
    job('retry', 11, 13),
    { ...job('skipped', 11, 12, 'skipped'), runner_id: null },
    { ...job('cancelled', 11, 12, 'cancelled'), runner_id: 0 },
  ])
  for (const { run } of [first, retry])
    Object.assign(run, {
      created_at: at(1),
      event: 'pull_request',
      pull_requests: [{ number: 789 }],
      head_sha: 'abc',
    })
  const previous = attempt(1, 'cancelled', 0, 18, [job('old', 2, 16)])
  Object.assign(previous.run, {
    id: 8,
    event: 'pull_request',
    pull_requests: [{ number: 789 }],
    head_sha: 'old',
  })
  const newer = attempt(1, 'success', 5, 18, [job('new', 6, 16)])
  Object.assign(newer.run, { ...previous.run, id: 9, created_at: at(5), head_sha: 'new' })
  const result = report({ sha: 'abc', attempts: [first, retry], context: [previous, newer] })
  assert.deepEqual(result.attempts[1].usage, {
    runnerSeconds: 120,
    peak: 1,
    missing: 0,
    unassigned: 2,
  })
  assert.equal(result.attempts[1].overlap.olderSHA.runnerSeconds, 180)
  assert.equal(result.workflows[0].runnerSeconds, 180)
})
