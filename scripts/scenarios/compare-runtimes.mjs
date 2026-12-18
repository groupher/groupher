import { execFileSync } from 'node:child_process'
import { writeFileSync } from 'node:fs'
import { performance } from 'node:perf_hooks'

import { digest } from './select.mjs'

const [planPath, reportPath, ...args] = process.argv.slice(2)
if (!planPath || !reportPath) throw new Error('需要计划与运行时对照报告的输出路径')

const binaries = {
  node: process.env.SCENARIO_NODE_BIN ?? 'node',
  bun: process.env.SCENARIO_BUN_BIN ?? 'bun',
}
const samples = []
const plans = []

for (const [index, runtime] of ['node', 'bun', 'bun', 'node'].entries()) {
  const started = performance.now()
  const binary = binaries[runtime]
  const output = execFileSync(binary, ['scripts/scenarios/select.mjs', ...args], {
    encoding: 'utf8',
    maxBuffer: 32 * 1024 * 1024,
  })
  const elapsedMs = Math.round(performance.now() - started)
  const plan = JSON.parse(output)
  const outputDigest = digest(plan)
  samples.push({ runtime, order: index + 1, elapsedMs, outputDigest, plan: plan.id })
  plans.push(plan)
}

const equivalent = new Set(samples.map(({ outputDigest }) => outputDigest)).size === 1
const differingFields = [...new Set(plans.flatMap(Object.keys))].filter(
  (key) => key !== 'id' && new Set(plans.map((plan) => JSON.stringify(plan[key]))).size > 1,
)
const versions = Object.fromEntries(
  Object.entries(binaries).map(([runtime, binary]) => [
    runtime,
    execFileSync(binary, ['--version'], { encoding: 'utf8' }).trim(),
  ]),
)

const setupMs = Object.fromEntries(
  Object.entries({
    node: process.env.SCENARIO_NODE_SETUP_MS,
    bun: process.env.SCENARIO_BUN_SETUP_MS,
    sharedPnpmInstall: process.env.SCENARIO_INSTALL_MS,
  })
    .filter(([, value]) => /^\d+$/.test(value ?? ''))
    .map(([key, value]) => [key, Number(value)]),
)
writeFileSync(
  reportPath,
  JSON.stringify({ equivalent, versions, setupMs, samples, differingFields }, null, 2) + '\n',
)
if (!equivalent) throw new Error('Node 和 Bun 生成的场景计划不一致')
writeFileSync(planPath, JSON.stringify(plans[1], null, 2) + '\n')
