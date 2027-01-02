import { execFileSync } from 'node:child_process'
import { mkdirSync, writeFileSync } from 'node:fs'
const env = process.env
const { CI_DOMAIN: domain, CI_TARGET: target } = env
if (!domain || !target) throw Error('缺少验证收据身份')
mkdirSync('.playwright/ci-receipts', { recursive: true })
writeFileSync(
  `.playwright/ci-receipts/${domain}-${target}.json`,
  JSON.stringify(
    {
      version: 1,
      planId: env.CI_PLAN_ID || null,
      execution: env.GITHUB_SHA,
      head: env.CI_HEAD || env.GITHUB_SHA,
      domain,
      target,
      run: env.GITHUB_RUN_ID,
      attempt: env.GITHUB_RUN_ATTEMPT,
      actualRevision: execFileSync('git', ['rev-parse', 'HEAD'], { encoding: 'utf8' }).trim(),
      selection: JSON.parse(env.CI_SELECTION || 'null'),
      commands: JSON.parse(env.CI_COMMAND_RESULTS || '{}'),
    },
    null,
    2,
  ),
)
