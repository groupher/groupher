import { mkdirSync, readFileSync, writeFileSync, readdirSync, existsSync } from 'node:fs'
import { join } from 'node:path'
import { createHash } from 'node:crypto'
import assert from 'node:assert/strict'
import { readHomeCounts } from '../../../scripts/ci/home-observation.mjs'
import { layout, merge } from './browser-shards.mjs'
import { registry, runtimeForFiles, productionInputsChanged } from './runtime-plan.mjs'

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
  const productionChanged = productionInputsChanged(process.env.CI_RUNTIME_PLAN, entries)
  const runtimes = Object.fromEntries(
    files.map((file) => [file, runtimeForFiles([file], entries, { productionChanged })]),
  )
  const overheads = history.overheads || baseline.overheads
  const candidates = [2, 3, 4].map((count) => {
    const adjusted = { ...overheads }
    if (count === 2) {
      const common = Math.min(...Object.values(overheads).filter(Number.isFinite))
      adjusted['2'] =
        (overheads['2'] || 0) +
        Math.max(0, (overheads['3'] || 0) - (Number.isFinite(common) ? common : 0))
    }
    const candidate = layout(files, timings, runtimes, adjusted, count)
    const executionMs = Math.max(...candidate.shards.map((shard) => shard.estimatedMs))
    // 每runner准备/产物消费成本纳入runner总量；额外业务BS2/BS3由固定尾部历史涵盖。
    const preparationMs = Number(history.preparationMs || baseline.preparationMs || 60000)
    return {
      count,
      plan: candidate,
      wallMs: preparationMs + executionMs,
      runnerMs:
        preparationMs * count + candidate.shards.reduce((sum, shard) => sum + shard.estimatedMs, 0),
    }
  })
  const viable = candidates.filter((candidate) => candidate.wallMs <= 240000)
  const chosen = (viable.length ? viable : candidates).sort((a, b) =>
    viable.length ? a.runnerMs - b.runnerMs || a.wallMs - b.wallMs : a.wallMs - b.wallMs,
  )[0]
  const plan = chosen.plan
  plan.infrastructureUnknown = productionChanged
  const declarations = entries.flatMap((entry) => {
    const runtime = entry.checks?.e2e?.runtime
    return Array.isArray(runtime) ? runtime : runtime ? [runtime] : []
  })
  const sources = [
    ...new Set([
      ...declarations.flatMap((declaration) => Object.keys(declaration.proof || {})),
      ...readdirSync('scenarios/registry')
        .filter((file) => file.endsWith('.json'))
        .map((file) => join('scenarios/registry', file)),
      'scenarios/schema/registry.json',
      'frontend/e2e/ci/runtime-plan.mjs',
      'frontend/e2e/ci/browser-shards.mjs',
      'frontend/e2e/ci/browser-shards-cli.mjs',
    ]),
  ].sort()
  plan.sourceIdentity = Object.fromEntries(
    sources.map((file) => [file, createHash('sha256').update(readFileSync(file)).digest('hex')]),
  )
  plan.runtimeDigest = createHash('sha256')
    .update(JSON.stringify(plan.sourceIdentity))
    .digest('hex')
  plan.capacity = {
    chosen: chosen.count,
    candidates: candidates.map(({ plan, ...cost }) => ({
      ...cost,
      serviceCandidates: plan.serviceCandidates || [],
    })),
    estimated: true,
  }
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
      `inbox=${!runtime || runtime.data.includes('search-ownership')}\ncount=${plan.shards.length}\nbs3=${Math.min(3, plan.shards.length)}\nmatrix=${JSON.stringify(plan.shards.map(({ id }) => id))}\n`,
    )
  }
} else {
  const read = (path) => JSON.parse(readFileSync(path, 'utf8'))
  const roots = readdirSync(source)
    .filter((name) => /^e2e-evidence-shard-[1-4]$/.test(name))
    .sort()
  const shards = roots.map((name) => {
    const root = join(source, name)
    const ledger = join(root, '.playwright/scenarios/home-observation.jsonl')
    const rawHome = readFileSync(ledger)
    const context = { ...JSON.parse(rawHome.toString().split('\n')[0]), ledger }
    const counts = readHomeCounts(context, { complete: true, root: process.cwd() })
    const summary = read(ledger + '.summary.json')
    const monitor = readFileSync(ledger + '.monitor.jsonl', 'utf8')
      .trim()
      .split('\n')
      .map((line) => JSON.parse(line))
    assert(
      monitor.length &&
        monitor.every(
          (row) => row.event === 'monitor.sample' && row.sessionId === context.sessionId,
        ),
      'Home监控中断或缺失',
    )
    assert.equal(summary.monitorSamples, monitor.length)
    for (const [index, row] of monitor.entries()) {
      assert.equal(
        createHash('sha256').update(rawHome.subarray(0, row.bytes)).digest('hex'),
        row.hash,
        'Home日志前缀与持续监测不符',
      )
      if (index)
        assert(
          row.at >= monitor[index - 1].at && row.at - monitor[index - 1].at <= 5000,
          'Home监控存在间断',
        )
    }
    for (const [key, value] of Object.entries(counts))
      assert.deepEqual(summary[key], value, 'Home原始日志与summary不符 ' + key)
    return {
      home: { counts, summary, monitor },
      plan: read(join(root, 'scenario-plan.json')),
      inventory: read(join(root, 'inventory.json')),
      layout: read(join(root, '.playwright/scenarios/browser-shard-plan.json')),
      runtime: read(join(root, '.playwright/scenarios/browser-runtime.json')),
      services: readFileSync(join(root, '.playwright/scenarios/service-processes.jsonl'), 'utf8')
        .trim()
        .split('\n')
        .map((line) => JSON.parse(line)),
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
