import { mkdirSync, readFileSync, writeFileSync, readdirSync, existsSync } from 'node:fs'
import { join } from 'node:path'
import { layout, merge } from './browser-shards.mjs'
import { registry, runtimeForFiles, productionInputsChanged } from './runtime-plan.mjs'
const shardIds = ['1', '2', '3', '4']

const [source, output] = process.argv.slice(2)
if (source === 'plan') {
  const directory = 'frontend/e2e/scenarios'
  const files = readdirSync(directory, { recursive: true })
    .filter((file) => file.endsWith('.live.spec.ts'))
    .map((file) => file.replaceAll('\\', '/'))
  const baseline = JSON.parse(readFileSync('scripts/ci/frontend-browser-history.json', 'utf8'))
  let history = baseline
  try {
    const restored = output && existsSync(output) ? JSON.parse(readFileSync(output, 'utf8')) : null
    if (
      restored?.workers === 2 &&
      restored.timings &&
      Object.values(restored.timings).some((ms) => Number.isFinite(ms) && ms > 0)
    )
      history = restored
  } catch {
    /* 历史仅用于调度；损坏时使用已核验双worker基线。 */
  }
  const timings = history.timings
  const entries = registry()
  const productionChanged = productionInputsChanged(process.env.CI_RUNTIME_PLAN)
  const runtimes = Object.fromEntries(
    files.map((file) => [file, runtimeForFiles([file], entries, { productionChanged })]),
  )
  const plan = layout(files, timings, runtimes, history.overheads || baseline.overheads)
  plan.history = {
    source: history.source || 'previous-successful-run',
    sources: history.sources || [],
    workers: 2,
  }
  for (const shard of plan.shards)
    shard.runtime = runtimeForFiles(shard.files, entries, { productionChanged })
  mkdirSync('.playwright/scenarios', { recursive: true })
  writeFileSync('.playwright/scenarios/browser-shard-plan.json', JSON.stringify(plan, null, 2))
  if (process.env.GITHUB_OUTPUT) {
    const runtime = plan.shards.find((shard) => shard.id === process.env.CI_BROWSER_SHARD)?.runtime
    const { appendFileSync } = await import('node:fs')
    appendFileSync(
      process.env.GITHUB_OUTPUT,
      `inbox=${!runtime || runtime.data.includes('search-ownership')}\n`,
    )
  }
} else {
  const read = (path) => JSON.parse(readFileSync(path, 'utf8'))
  const shards = shardIds.map((shard) => {
    const root = join(source, 'e2e-evidence-shard-' + shard)
    return {
      plan: read(join(root, 'scenario-plan.json')),
      inventory: read(join(root, 'inventory.json')),
      layout: read(join(root, '.playwright/scenarios/browser-shard-plan.json')),
      runtime: read(join(root, '.playwright/scenarios/browser-runtime.json')),
      report: read(join(root, 'full-e2e/e2e/report.json')),
    }
  })
  const report = merge(shards, {
    workflow: process.env.GITHUB_WORKFLOW,
    run: process.env.GITHUB_RUN_ID,
    attempt: process.env.GITHUB_RUN_ATTEMPT,
    commit: process.env.SCENARIO_HEAD,
    base: process.env.APPROVED_BASE,
  })
  mkdirSync(join(output, 'full-e2e/e2e'), { recursive: true })
  writeFileSync(join(output, 'scenario-plan.json'), JSON.stringify(shards[0].plan))
  writeFileSync(join(output, 'browser-shard-plan.json'), JSON.stringify(shards[0].layout))
  writeFileSync(
    join(output, 'browser-runtime.json'),
    JSON.stringify(shards.map((shard) => shard.runtime)),
  )
  writeFileSync(join(output, 'full-e2e/e2e/report.json'), JSON.stringify(report))
  const timings = {}
  for (const sample of report.samples)
    timings[sample.file] = (timings[sample.file] || 0) + (sample.durationMs || 0)
  writeFileSync(
    join(output, 'browser-timing-history.json'),
    JSON.stringify({
      workers: 2,
      source: 'previous-successful-run',
      sources: [{ run: process.env.GITHUB_RUN_ID, attempt: process.env.GITHUB_RUN_ATTEMPT }],
      timings,
      overheads: Object.fromEntries(
        shards.map((entry, index) => [
          String(index + 1),
          Math.max(
            0,
            entry.report.durationMs -
              Math.max(...entry.report.samples.map((sample) => Date.parse(sample.finishedAt))) +
              Math.min(...entry.report.samples.map((sample) => Date.parse(sample.startedAt))),
          ),
        ]),
      ),
    }),
  )
}
