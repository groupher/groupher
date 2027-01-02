import { spawnSync, execFileSync } from 'node:child_process'
import { mkdirSync, writeFileSync } from 'node:fs'

const { CI_WORKSPACE: workspace, CI_TARGET: target, CI_DOMAIN: domain, CI_COMMANDS } = process.env
if (!workspace || !target || !domain) throw Error('缺少质量检查身份')
const commands = JSON.parse(CI_COMMANDS)
if (
  !Array.isArray(commands) ||
  !commands.length ||
  commands.some((command) => typeof command !== 'string')
)
  throw Error('缺少质量检查命令')
const started = Date.now()
const results = commands.map((command) => {
  const start = Date.now()
  const result = spawnSync('pnpm', ['--filter', workspace, 'run', command], { stdio: 'inherit' })
  return {
    command,
    originalJob: `${command} (${target})`,
    started: start,
    durationMs: Date.now() - start,
    status: result.status ?? 1,
    signal: result.signal,
    error: result.error?.message,
  }
})
mkdirSync('.playwright/ci-receipts', { recursive: true })
writeFileSync(
  `.playwright/ci-receipts/${domain}-${target}.json`,
  JSON.stringify(
    {
      version: 1,
      planId: process.env.CI_PLAN_ID || null,
      execution: process.env.GITHUB_SHA,
      head: process.env.CI_HEAD || process.env.GITHUB_SHA,
      domain,
      target,
      workspace,
      actualRevision: execFileSync('git', ['rev-parse', 'HEAD'], { encoding: 'utf8' }).trim(),
      run: process.env.GITHUB_RUN_ID,
      attempt: process.env.GITHUB_RUN_ATTEMPT,
      started,
      durationMs: Date.now() - started,
      commands: results,
    },
    null,
    2,
  ),
)
if (results.some(({ status }) => status !== 0)) process.exitCode = 1
