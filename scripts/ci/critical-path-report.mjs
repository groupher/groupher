#!/usr/bin/env node
// 只读统计：所有时间为秒。Job 启动延迟包含依赖等待，不能当作纯 Runner 排队。
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'

const seconds = (start, end) => {
  const a = Date.parse(start)
  const b = Date.parse(end)
  return Number.isFinite(a) && Number.isFinite(b) && b >= a ? (b - a) / 1000 : null
}
const sum = (values) => values.reduce((total, value) => total + (value ?? 0), 0)

// 区间采用左闭右开，结束与开始同秒时不重复占槽。
function usage(jobs) {
  const events = []
  let runnerSeconds = 0
  let missing = 0
  let unassigned = 0
  for (const job of jobs) {
    if (job.carriedOver) continue
    if (!job.runnerId) {
      unassigned++
      continue
    }
    const start = Date.parse(job.startedAt)
    const end = Date.parse(job.completedAt)
    if (job.elapsedSeconds === null) {
      missing++
      continue
    }
    runnerSeconds += job.elapsedSeconds
    if (end > start) events.push([start, 1], [end, -1])
  }
  let active = 0
  let peak = 0
  for (const [, delta] of events.sort(([a, x], [b, y]) => a - b || x - y)) {
    active += delta
    peak = Math.max(peak, active)
  }
  return { runnerSeconds, peak, missing, unassigned }
}

function sampledOverlap(target, context) {
  const start = Date.parse(target.attempt === 1 ? target.createdAt : target.startedAt)
  const end = Math.max(
    ...target.jobs
      .filter((job) => !job.carriedOver && job.elapsedSeconds !== null)
      .map((job) => Date.parse(job.completedAt)),
  )
  if (!target.pr || !Number.isFinite(start) || !(end > start)) return null
  const otherPR = []
  const olderSHA = []
  let unknown = 0
  for (const sample of context) {
    if (!sample.pr || !sample.sha || !Number.isFinite(Date.parse(sample.createdAt))) {
      unknown++
      continue
    }
    if (sample.pr === target.pr) {
      if (sample.sha === target.sha) continue
      const earlier = Date.parse(sample.firstCreatedAt)
      const current = Date.parse(target.firstCreatedAt)
      if (!Number.isFinite(earlier) || !Number.isFinite(current) || earlier === current) {
        unknown++
        continue
      }
      if (earlier > current) continue
    }
    const destination = sample.pr === target.pr ? olderSHA : otherPR
    for (const job of sample.jobs) {
      if (job.carriedOver) continue
      const started = Date.parse(job.startedAt)
      const earliest = Number.isFinite(started) ? started : Date.parse(job.createdAt)
      const from = Math.max(start, earliest)
      const to = Math.min(end, Date.parse(job.completedAt))
      // 单侧时间也足以排除窗口外的 Job。边界未知时保留缺失记录。
      if (from >= end || to <= start || from >= to) continue
      if (!job.runnerId || job.elapsedSeconds === null) {
        destination.push(job)
      } else {
        destination.push({
          runnerId: job.runnerId,
          startedAt: new Date(from).toISOString(),
          completedAt: new Date(to).toISOString(),
          elapsedSeconds: (to - from) / 1000,
        })
      }
    }
  }
  return { otherPR: usage(otherPR), olderSHA: usage(olderSHA), unknownAttempts: unknown }
}

function normalize({ run, jobs }) {
  const prs = run.pull_requests
  return {
    pr: run.event === 'pull_request' && prs?.length === 1 ? prs[0].number : null,
    sha: run.head_sha,
    runId: run.id,
    workflow: run.name,
    attempt: run.run_attempt,
    conclusion: run.conclusion,
    url: run.html_url,
    createdAt: run.created_at,
    startedAt: run.run_started_at,
    // updated_at 不是严格完成时间；只在终态时作为 API 可得的近似上界。
    terminalUpdatedAt: run.status === 'completed' ? run.updated_at : null,
    wallSecondsApprox:
      run.status === 'completed' ? seconds(run.run_started_at, run.updated_at) : null,
    launchDelaySeconds: seconds(run.created_at, run.run_started_at),
    jobs: jobs.map((job) => ({
      createdAt: job.created_at ?? null,
      startedAt: job.started_at ?? null,
      completedAt: job.completed_at ?? null,
      waitSeconds: seconds(job.created_at, job.started_at),
      id: job.id,
      runnerId: job.runner_id ?? null,
      name: job.name,
      conclusion: job.conclusion,
      startDelaySeconds: seconds(run.run_started_at, job.started_at),
      // 此项混合依赖、并发组和 Runner 等待，API 不足以再拆分。
      startDelayIncludesDependencies: true,
      elapsedSeconds: seconds(job.started_at, job.completed_at),
      // 部分重跑会沿用旧 Job 的时间；保留证据，但不再次计入本次执行成本。
      carriedOver:
        run.run_attempt > 1 && Date.parse(job.started_at) < Date.parse(run.run_started_at),
      steps: (job.steps ?? []).map((step) => ({
        name: step.name,
        startedAt: step.started_at ?? null,
        completedAt: step.completed_at ?? null,
        conclusion: step.conclusion,
        elapsedSeconds: seconds(step.started_at, step.completed_at),
      })),
    })),
  }
}

/**
 * 按 SHA 汇总 API 或离线输入中的全部运行尝试，区分墙钟、Job 成本与未知时间。
 * @param {{sha: string, observedAt?: string, attempts: Array<{run: object, jobs: object[]}>}} input
 * @returns {object} 含工作流汇总、分片、SQL 分段及统计限制的只读报告。
 */
export function report(input) {
  const attempts = input.attempts.map(normalize)
  const context = input.context?.map(normalize)
  const samples = [...attempts, ...(context ?? [])]
  const created = new Map(
    samples.filter((row) => row.attempt === 1).map((row) => [row.runId, row.createdAt]),
  )
  for (const row of samples) row.firstCreatedAt = created.get(row.runId) ?? null
  const ids = samples.map(({ runId, attempt }) => `${runId}:${attempt}`)
  if (new Set(ids).size !== ids.length) throw new Error('重复采样同一运行 attempt')
  const workflows = [...new Set(attempts.map((attempt) => attempt.workflow))].map((name) => {
    const group = attempts.filter((attempt) => attempt.workflow === name)
    const successful = group.filter((attempt) => attempt.conclusion === 'success')
    const first = group
      .map((attempt) => attempt.createdAt)
      .filter(Boolean)
      .sort()[0]
    const firstSuccess = successful
      .map((attempt) => attempt.terminalUpdatedAt)
      .filter(Boolean)
      .sort()
      .at(0)
    return {
      name,
      attempts: group.length,
      failedAttempts: group.filter((attempt) => attempt.conclusion === 'failure').length,
      cancelledAttempts: group.filter((attempt) => attempt.conclusion === 'cancelled').length,
      firstTriggerToSuccessSecondsApprox: firstSuccess ? seconds(first, firstSuccess) : null,
      jobsWithoutDuration: group
        .flatMap((attempt) => attempt.jobs)
        .filter((job) => job.elapsedSeconds === null).length,
      runnerSeconds: usage(group.flatMap(({ jobs }) => jobs)).runnerSeconds,
      // 取消整次运行之前已完成的 Job 也消耗资源，因此按整次取消运行累加。
      cancelledRunSeconds: sum(
        group
          .filter((attempt) => attempt.conclusion === 'cancelled')
          .flatMap((attempt) =>
            attempt.jobs
              .filter((job) => !job.carriedOver && job.runnerId)
              .map((job) => job.elapsedSeconds),
          ),
      ),
    }
  })
  return {
    sha: input.sha,
    observedAt: input.observedAt ?? null,
    limitations: [
      '未配置 required checks，不能把所有工作流完成时间视为正式签收时间。',
      'Job 启动延迟无法分离依赖、并发组和 Runner 排队。',
      'updated_at 为终态近似时间；SQL 仅按现有步骤名称识别，缺少分段步骤时保持未知。',
      'waitSeconds 使用 Job 创建到启动时间；负值、无效或缺失时间记为 null。未完成或缺少时间的 Job 不计入已知峰值和累计。',
      '峰值按已知 Job 区间计算，不能推断实际槽位或依赖关系；末尾路径只表示最后完成的 Job。',
      '同期样本仅含显式传入的运行，按首次创建或重跑启动至最后已知 Job 完成时间裁剪；旧 SHA 按同 PR 更早创建的运行推断，非完整仓库统计。',
      'runnerSeconds 仅累加有 runner_id 的已知 Job 时长，排除沿用 Job；unassigned 统计无分配记录，missing 统计已分配但缺少时长。',
    ],
    workflows,
    usage: usage(attempts.flatMap(({ jobs }) => jobs)),
    contextAttempts:
      context?.map(({ runId, attempt, pr, sha }) => ({ runId, attempt, pr, sha })) ?? null,
    attempts: attempts.map((attempt) => {
      const failedSteps = attempt.jobs.flatMap((job) =>
        job.steps
          .filter((step) => step.conclusion === 'failure')
          .map((step) => ({ job: job.name, step: step.name, completedAt: step.completedAt })),
      )
      const failureTimingUnknown = failedSteps.some(
        ({ completedAt }) => !Number.isFinite(Date.parse(completedAt)),
      )
      failedSteps.sort((a, b) => Date.parse(a.completedAt) - Date.parse(b.completedAt))
      return {
        ...attempt,
        usage: usage(attempt.jobs),
        jobsWithoutWait: attempt.jobs.filter((job) => !job.carriedOver && job.waitSeconds === null)
          .length,
        overlap: context ? sampledOverlap(attempt, context) : null,
        lastJobs: attempt.jobs
          .filter((job) => !job.carriedOver && job.elapsedSeconds !== null)
          .sort((a, b) => Date.parse(b.completedAt) - Date.parse(a.completedAt))
          .filter(
            (job, _, sorted) => Date.parse(job.completedAt) === Date.parse(sorted[0].completedAt),
          )
          .map(({ id, name, completedAt }) => ({ id, name, completedAt })),
        partitions: attempt.jobs.filter((job) => /partition|shard/i.test(job.name)),
        sqlComparisons: attempt.jobs
          .filter((job) => /sql/i.test(job.name))
          .flatMap((job) =>
            job.steps
              .filter((step) =>
                ['Measure baseline when supported', 'Measure candidate'].includes(step.name),
              )
              .map((step) => ({ job: job.name, ...step })),
          ),
        firstFailure: failureTimingUnknown ? null : (failedSteps[0] ?? null),
        failureTimingUnknown,
        failedSteps,
      }
    }),
  }
}

function api(endpoint) {
  return JSON.parse(
    execFileSync('gh', ['api', '--paginate', '--slurp', endpoint], {
      encoding: 'utf8',
      maxBuffer: 32 * 1024 * 1024,
    }),
  )
}

/**
 * 只读获取指定 SHA 的运行及全部 attempt；可用运行 ID 限定采样范围。
 * @param {string} repo GitHub owner/repo。
 * @param {string} sha 完整 40 位提交 SHA，单次运行也必须匹配。
 * @param {string | undefined} runId 可选的数字运行 ID。
 * @param {Function} readApi 返回分页响应数组的 API 读取器，测试可注入离线实现。
 * @returns {object} 可直接传给 report 的原始运行和 Job 输入。
 */
export function collect(repo, sha, runId, readApi = api) {
  if (!/^[\w.-]+\/[\w.-]+$/.test(repo) || !/^[a-f0-9]{40}$/i.test(sha))
    throw new Error('需要 owner/repo 和完整 40 位 SHA')
  sha = sha.toLowerCase()
  if (runId && !/^[0-9]+$/.test(String(runId))) throw new Error('--run 需要数字运行 ID')
  const runs = runId
    ? readApi(`repos/${repo}/actions/runs/${runId}`)
    : readApi(`repos/${repo}/actions/runs?head_sha=${sha}&per_page=100`).flatMap(
        (page) => page.workflow_runs,
      )
  if (runs.some((run) => run.head_sha !== sha)) throw new Error('运行 SHA 与指定 SHA 不一致')
  const attempts = readAttempts(repo, runs, readApi)
  return { sha, observedAt: new Date().toISOString(), attempts }
}

function readAttempts(repo, runs, readApi) {
  return runs.flatMap((latest) =>
    Array.from({ length: latest.run_attempt }, (_, i) => {
      const attempt = i + 1
      const endpoint = `repos/${repo}/actions/runs/${latest.id}/attempts/${attempt}`
      const run = readApi(endpoint)[0]
      if (run.head_sha !== latest.head_sha || run.run_attempt !== attempt || run.id !== latest.id) {
        throw new Error('运行 attempt 身份不一致')
      }
      const jobs = readApi(`${endpoint}/jobs?per_page=100`).flatMap((page) => page.jobs)
      return { run, jobs }
    }),
  )
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const args = process.argv.slice(2)
  try {
    const sampleAt = args.indexOf('--context')
    const samples = sampleAt < 0 ? [] : args.splice(sampleAt).slice(1)
    if (
      sampleAt >= 0 &&
      (!samples.length || samples.some((id) => !/^\d+$/.test(id)) || args[0] === '--fixture')
    ) {
      throw new Error('--context 需要一个或多个数字运行 ID')
    }
    const input =
      args[0] === '--fixture'
        ? JSON.parse(readFileSync(args[1], 'utf8'))
        : args.length === 2 || (args.length === 4 && args[2] === '--run')
          ? collect(args[0], args[1], args[3])
          : (() => {
              throw new Error(
                '用法: node scripts/ci/critical-path-report.mjs owner/repo SHA [--run RUN_ID] [--context RUN_ID ...] | --fixture file.json',
              )
            })()
    if (samples.length) {
      const runs = samples.flatMap((id) => api(`repos/${args[0]}/actions/runs/${id}`))
      input.context = readAttempts(args[0], runs, api)
    }
    console.log(JSON.stringify(report(input), null, 2))
  } catch (error) {
    console.error(error.message)
    process.exitCode = 1
  }
}
