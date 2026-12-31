#!/usr/bin/env node
// 只读统计：所有时间为秒。Job 启动延迟包含依赖等待，不能当作纯 Runner 排队。
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'

const seconds = (start, end) => {
  const a = Date.parse(start)
  const b = Date.parse(end)
  return Number.isFinite(a) && Number.isFinite(b) ? Math.max(0, (b - a) / 1000) : null
}
const sum = (values) => values.reduce((total, value) => total + (value ?? 0), 0)

/**
 * 按 SHA 汇总 API 或离线输入中的全部运行尝试，区分墙钟、Job 成本与未知时间。
 * @param {{sha: string, observedAt?: string, attempts: Array<{run: object, jobs: object[]}>}} input
 * @returns {object} 含工作流汇总、分片、SQL 分段及统计限制的只读报告。
 */
export function report(input) {
  const attempts = input.attempts.map(({ run, jobs }) => ({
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
      id: job.id,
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
  }))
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
      runnerSeconds: sum(
        group.flatMap((attempt) =>
          attempt.jobs.filter((job) => !job.carriedOver).map((job) => job.elapsedSeconds),
        ),
      ),
      // 取消整次运行之前已完成的 Job 也消耗资源，因此按整次取消运行累加。
      cancelledRunSeconds: sum(
        group
          .filter((attempt) => attempt.conclusion === 'cancelled')
          .flatMap((attempt) =>
            attempt.jobs.filter((job) => !job.carriedOver).map((job) => job.elapsedSeconds),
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
      '仅统计指定 SHA；同一 PR 旧 SHA 的取消成本需要分别采样。',
      'runnerSeconds 仅累加已知 Job 时长并排除早于本次 attempt 启动的沿用 Job；缺失项单独列出。',
    ],
    workflows,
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
  const attempts = runs.flatMap((latest) =>
    Array.from({ length: latest.run_attempt }, (_, i) => {
      const attempt = i + 1
      const endpoint = `repos/${repo}/actions/runs/${latest.id}/attempts/${attempt}`
      const run = readApi(endpoint)[0]
      const jobs = readApi(`${endpoint}/jobs?per_page=100`).flatMap((page) => page.jobs)
      return { run, jobs }
    }),
  )
  return { sha, observedAt: new Date().toISOString(), attempts }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const args = process.argv.slice(2)
  try {
    const input =
      args[0] === '--fixture'
        ? JSON.parse(readFileSync(args[1], 'utf8'))
        : args.length === 2 || (args.length === 4 && args[2] === '--run')
          ? collect(args[0], args[1], args[3])
          : (() => {
              throw new Error(
                '用法: node scripts/ci/critical-path-report.mjs owner/repo SHA [--run RUN_ID] | --fixture file.json',
              )
            })()
    console.log(JSON.stringify(report(input), null, 2))
  } catch (error) {
    console.error(error.message)
    process.exitCode = 1
  }
}
