import { execFileSync } from 'node:child_process'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

import { openGithubEnvironment } from '../../scenarios/support/environment/github.ts'
import { assertNoResidualRuns } from '../../scenarios/support/environment/recovery.ts'
import { recoverLocalCase } from '../../scenarios/support/environment/runner.ts'
import { digest, makePlan } from './select.mjs'
import { discoverSystem, runSystem, writeSystemReports } from './system.mjs'
import { summarizeSystem } from './summary.mjs'
import { root } from './validate.mjs'

const directory = join(root, '.playwright/scenarios/bs2-ci')
const read = (file) => JSON.parse(readFileSync(file, 'utf8'))
const write = (file, value) => writeFileSync(file, JSON.stringify(value, null, 2))

async function main() {
  const candidate = execFileSync('git', ['rev-parse', 'HEAD'], {
    cwd: root,
    encoding: 'utf8',
  }).trim()
  const environment = await openGithubEnvironment(root, candidate)
  const system = discoverSystem(join(root, 'scripts/scenarios/bs2-ci'))
  const unit = system.get('bs2.github.' + process.argv[2])
  if (!unit) throw new Error('未知自验入口')
  const requirements = unit.steps.map((step) => ({ id: 'bs2.fixture', name: step, steps: [step] }))
  unit.requirements = requirements
  const plan = makePlan({
    entries: [{ id: 'bs2.fixture', checks: { system: { tests: [unit.key] } } }],
    units: { system },
    checks: ['system'],
    full: true,
    identity: { candidate, revision: candidate, baseline: candidate },
  })
  const out = join(directory, unit.key)
  mkdirSync(out, { recursive: true })
  write(join(out, 'plan.json'), plan)
  const result = await runSystem(plan, out, system)
  const [part] = result.shards
  writeSystemReports(
    out,
    {
      version: 1,
      plan: plan.id,
      commit: candidate,
      revision: candidate,
      check: 'system',
      side: 'candidate',
      workflow: process.env.GITHUB_WORKFLOW,
      run: process.env.GITHUB_RUN_ID,
      attempt: process.env.GITHUB_RUN_ATTEMPT,
      job: process.env.GITHUB_JOB,
      mode: 'selected',
      durationMs: part.durationMs,
      toolchain: { runtime: 'bun', version: process.versions.bun },
      lockfile: digest(readFileSync(join(root, 'pnpm-lock.yaml'))),
      measurement: null,
    },
    result.shards,
  )
  const report = read(join(out, unit.key, 'report.json'))
  const summary = summarizeSystem(plan, [report], {
    run: process.env.GITHUB_RUN_ID,
    attempt: process.env.GITHUB_RUN_ATTEMPT,
    workflow: process.env.GITHUB_WORKFLOW,
    job: process.env.GITHUB_JOB,
  })
  write(join(out, 'summary.json'), summary)
  if (unit.key === 'bs2.github.identity') {
    if (result.status !== 0 || report.cleanup !== 'cleaned' || !summary.passed)
      throw new Error('身份自验失败')
    await assertNoResidualRuns(environment)
    return
  }
  const sample = report.samples[0]
  if (
    summary.passed ||
    summary.results.find((item) => item.name === 'ready')?.status !== 'passed' ||
    report.status !== 1 ||
    report.cleanup !== 'pending' ||
    sample?.status !== 'failed' ||
    sample.steps.length !== 1 ||
    sample.steps[0]?.step !== 'ready' ||
    sample.steps[0]?.status !== 'passed' ||
    sample.failure?.type !== 'interrupted' ||
    sample.failure.step !== 'interrupt'
  )
    throw new Error('强杀证据缺失')
}

async function recover() {
  const key = 'bs2.github.interrupt'
  const out = join(directory, key)
  const plan = read(join(out, 'plan.json'))
  const unit = plan.selected.system[key]
  const report = read(join(out, key, 'report.json'))
  const { id, ...payload } = plan
  if (
    id !== digest(payload) ||
    report.plan !== plan.id ||
    unit?.key !== key ||
    unit.environment !== 'github'
  )
    throw new Error('BS2 回收计划身份不符')
  await recoverLocalCase(root, plan, unit, report.seedRun)
  await assertNoResidualRuns(await openGithubEnvironment(root, plan.candidate))
  write(join(out, 'recovery.json'), { key, plan: plan.id, run: report.seedRun, cleanup: 'cleaned' })
}

try {
  if (process.argv[2] === 'recover') await recover()
  else await main()
} catch {
  console.error('BS2 受管自验或回收失败')
  process.exitCode = 1
}
