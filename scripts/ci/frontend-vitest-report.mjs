import { spawnSync, execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { cpus, arch, platform } from 'node:os'
import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const root = fileURLToPath(new URL('../../', import.meta.url))
const config = 'frontend/core/vitest.config.mts'
const workspacePrefixes = [
  'frontend/apply/',
  'frontend/community/',
  'frontend/dash/',
  'frontend/inspire-me/',
  'frontend/landing/',
  'frontend/widget/',
  'backend/auth/',
  'infra/dev-gateway/',
]
const workerCount = 2
const read = (file) => JSON.parse(readFileSync(file, 'utf8'))
const write = (file, value) => writeFileSync(file, JSON.stringify(value, null, 2) + '\n')
const relativeFile = (file) =>
  path.relative(root, path.resolve(root, file)).split(path.sep).join('/')
const sorted = (values) => [...new Set(values)].sort()

function vitest(args, env = process.env) {
  const result = spawnSync(
    process.execPath,
    ['x', '--bun', '--no-install', 'vitest', '--config', config, ...args],
    {
      cwd: root,
      stdio: 'inherit',
      env,
    },
  )
  if (result.error) throw result.error
  return result.status ?? 1
}

/** Read final Vitest file statuses and native JSON fallback durations. */
export function fileResults(report) {
  return report.testResults.map((test) => {
    const durationMs = Number.isFinite(test.endTime - test.startTime)
      ? Math.max(1, test.endTime - test.startTime)
      : Math.max(
          1,
          test.assertionResults.reduce((sum, assertion) => sum + (assertion.duration || 0), 0),
        )
    return { file: relativeFile(test.name), status: test.status, durationMs }
  })
}

/** Allocate files in descending observed duration to the lightest estimated shard. */
export function balance(files, timings, count) {
  const observed = Object.values(timings)
    .filter((ms) => Number.isFinite(ms) && ms > 0)
    .sort((a, b) => a - b)
  const fallbackMs = observed.length ? observed[Math.floor(observed.length / 2)] : 1000
  const shards = Array.from({ length: count }, (_, index) => ({
    index: index + 1,
    files: [],
    estimatedMs: 0,
  }))
  const ranked = files
    .map((file) => ({ file, ms: timings[file] || fallbackMs }))
    .sort((left, right) => right.ms - left.ms || left.file.localeCompare(right.file))
  for (const { file, ms } of ranked) {
    const shard = shards.reduce((least, candidate) =>
      candidate.estimatedMs < least.estimatedMs ? candidate : least,
    )
    shard.files.push(file)
    shard.estimatedMs += ms
  }
  return { fallbackMs, shards }
}

/** Report-only selection. Unknown or shared inputs select the whole test suite. */
export function affectedFiles(files, nativeFiles, changed, nativeSucceeded) {
  if (!nativeSucceeded) return { files, reason: 'native-selection-failed' }
  const workspaces = new Set()
  for (const file of changed) {
    if (file.startsWith('docs/') || /^README\.md$/.test(file)) continue
    const workspace = workspacePrefixes.find((prefix) => file.startsWith(prefix))
    if (
      !workspace ||
      /(^|\/)(package\.json|tsconfig[^/]*\.json|vite\.config\..*|vitest\.config\..*|vitest\.setup\..*|routeTree\.gen\..*|generated)(\/|$)/.test(
        file,
      )
    ) {
      return { files, reason: 'shared-or-unclassified-input' }
    }
    workspaces.add(workspace)
  }
  const universe = new Set(files)
  const selected = nativeFiles.filter((file) => universe.has(file))
  for (const file of files) {
    if ([...workspaces].some((prefix) => file.startsWith(prefix))) selected.push(file)
  }
  return { files: sorted(selected), reason: 'native-and-owning-workspaces' }
}

function execute(files, directory) {
  mkdirSync(directory, { recursive: true })
  const report = path.join(directory, 'vitest.json')
  const timingFile = path.join(directory, 'module-timing.json')
  const start = Date.now()
  const status = vitest(
    [
      'run',
      '--maxWorkers',
      String(workerCount),
      '--reporter=json',
      '--reporter=./scripts/ci/vitest-module-timing.mjs',
      '--outputFile',
      report,
      ...files,
    ],
    { ...process.env, VITEST_MODULE_REPORT: timingFile },
  )
  const timing = new Map(read(timingFile).map((row) => [relativeFile(row.file), row]))
  const results = fileResults(read(report)).map((row) => ({
    ...row,
    durationMs: timing.get(row.file)?.durationMs || row.durationMs,
    timingMissing: !timing.has(row.file),
    phases: timing.get(row.file)?.phases,
    workerId: timing.get(row.file)?.workerId,
  }))
  const output = {
    status,
    durationMs: Date.now() - start,
    runtime: {
      bun: process.versions.bun,
      platform: platform(),
      arch: arch(),
      cpuCount: cpus().length,
      workerCount,
    },
    results,
  }
  write(path.join(directory, 'result.json'), output)
  return output
}

function baseline(base, directory) {
  mkdirSync(directory, { recursive: true })
  const allFile = path.join(directory, 'files.json')
  const nativeFile = path.join(directory, 'native.json')
  if (vitest(['list', '--filesOnly', '--json', allFile]))
    throw new Error('Unable to enumerate Vitest files')
  const files = sorted(read(allFile).map(({ file }) => relativeFile(file)))
  const changed = execFileSync('git', ['diff', '--name-only', '-z', `${base}...HEAD`], {
    cwd: root,
    encoding: 'utf8',
  })
    .split('\0')
    .filter(Boolean)
  const nativeStatus = vitest(['list', '--changed', base, '--filesOnly', '--json', nativeFile])
  let nativeFiles = []
  let nativeSucceeded = nativeStatus === 0
  try {
    nativeFiles = read(nativeFile).map(({ file }) => relativeFile(file))
  } catch {
    nativeSucceeded = false
  }
  const uncertain = changed.some((file) => {
    const absolute = path.join(root, file)
    if (!existsSync(absolute)) return true
    if (!/\.[cm]?[tj]sx?$/.test(file)) return false
    return /import\s*\(|import\.meta\.glob|require\s*\(/.test(readFileSync(absolute, 'utf8'))
  })
  const full = execute([], directory)
  const timings = Object.fromEntries(full.results.map(({ file, durationMs }) => [file, durationMs]))
  const versions = {
    bun: process.versions.bun,
    vitest: read(path.join(root, 'node_modules/vitest/package.json')).version,
    platform: platform(),
    arch: arch(),
    cpuCount: cpus().length,
    workerCount,
    commit: execFileSync('git', ['rev-parse', 'HEAD'], { cwd: root, encoding: 'utf8' }).trim(),
  }
  const plan = {
    base,
    versions,
    files,
    timings,
    changed,
    nativeFiles: sorted(nativeFiles),
    affected: uncertain
      ? { files, reason: 'dynamic-or-missing-input' }
      : affectedFiles(files, nativeFiles, changed, nativeSucceeded),
    partitions: { 4: balance(files, timings, 4), 8: balance(files, timings, 8) },
  }
  write(path.join(directory, 'plan.json'), plan)
  return plan
}

/** Reconcile the full run, affected set and each shard group without enforcing a budget. */
export function compare(plan, full, groups) {
  const expected = new Set(plan.files)
  const fullTimingMissing = full.results
    .filter((result) => result.timingMissing)
    .map((result) => result.file)
  const fullFailed = sorted(
    full.results.filter((item) => item.status === 'failed').map((item) => item.file),
  )
  const selected = new Set(plan.affected.files)
  const missedFailures = fullFailed.filter((file) => !selected.has(file))
  const shards = Object.fromEntries(
    [4, 8].map((count) => {
      const counts = new Map()
      const records = groups[count]
      for (const { results } of records) {
        for (const { file } of results) counts.set(file, (counts.get(file) || 0) + 1)
      }
      const failed = sorted(
        records.flatMap(({ results }) =>
          results.filter((item) => item.status === 'failed').map((item) => item.file),
        ),
      )
      return [
        count,
        {
          missing: plan.files.filter((file) => !counts.has(file)),
          duplicates: sorted(
            [...counts].filter(([, occurrences]) => occurrences > 1).map(([file]) => file),
          ),
          unexpected: sorted([...counts.keys()].filter((file) => !expected.has(file))),
          failed,
          runnerMismatch: records.filter(
            (record) =>
              !record.runtime ||
              ['bun', 'platform', 'arch', 'cpuCount', 'workerCount'].some(
                (key) => record.runtime[key] !== plan.versions[key],
              ),
          ).length,
          timingMissing: records.flatMap(({ results }) =>
            results.filter((result) => result.timingMissing).map((result) => result.file),
          ),
          failuresMissingFromFull: failed.filter((file) => !fullFailed.includes(file)),
          fullFailuresMissingFromShards: fullFailed.filter((file) => !failed.includes(file)),
          executionMs: Math.max(...records.map((record) => record.durationMs)),
          aggregateExecutionMs: records.reduce((sum, record) => sum + record.durationMs, 0),
        },
      ]
    }),
  )
  return {
    fullFailed,
    fullTimingMissing,
    missedFailures,
    fullMissing: plan.files.filter((file) => !full.results.some((item) => item.file === file)),
    affectedCount: selected.size,
    totalFiles: expected.size,
    affectedEstimatedMs: plan.affected.files.reduce(
      (sum, file) => sum + (plan.timings[file] || plan.partitions[4].fallbackMs),
      0,
    ),
    fullEstimatedMs: plan.files.reduce(
      (sum, file) => sum + (plan.timings[file] || plan.partitions[4].fallbackMs),
      0,
    ),
    shards,
  }
}

function summarize(directory) {
  const plan = read(path.join(directory, 'baseline/plan.json'))
  const full = read(path.join(directory, 'baseline/result.json'))
  const groups = Object.fromEntries(
    [4, 8].map((count) => [
      count,
      Array.from({ length: count }, (_, index) =>
        read(path.join(directory, `shard-${count}-${index + 1}/result.json`)),
      ),
    ]),
  )
  const result = compare(plan, full, groups)
  const jobFile = path.join(directory, 'jobs.json')
  const jobs = read(jobFile).jobs
  const cost = {}
  for (const count of [1, 4, 8]) {
    const matching = jobs.filter((job) =>
      count === 1
        ? job.name === 'Vitest full baseline'
        : job.name.startsWith(`Vitest ${count} shards /`),
    )
    cost[count] = matching.map((job) => ({
      name: job.name,
      wallMs: Date.parse(job.completed_at) - Date.parse(job.started_at),
      installMs: job.steps
        .filter((step) => step.name === 'Install dependencies')
        .reduce(
          (sum, step) => sum + Date.parse(step.completed_at) - Date.parse(step.started_at),
          0,
        ),
    }))
  }
  const jobCosts = Object.fromEntries(
    Object.entries(cost).map(([count, records]) => [
      count,
      {
        longestJobMs: Math.max(...records.map((record) => record.wallMs)),
        runnerMinutes: records.reduce((sum, record) => sum + record.wallMs, 0) / 60000,
        installMinutes: records.reduce((sum, record) => sum + record.installMs, 0) / 60000,
        jobs: records,
      },
    ]),
  )
  const report = {
    mode: 'report-only',
    versions: plan.versions,
    base: plan.base,
    selection: plan.affected.reason,
    fullDurationMs: full.durationMs,
    ...result,
    jobCosts,
  }
  write(path.join(directory, 'summary.json'), report)
  console.log(JSON.stringify(report, null, 2))
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [command, ...args] = process.argv.slice(2)
  if (command === 'baseline') baseline(args[0], path.resolve(args[1]))
  else if (command === 'shard') {
    const [planFile, count, index, directory] = args
    const plan = read(planFile)
    const shard = plan.partitions[count].shards[Number(index) - 1]
    if (!shard.files.length) throw new Error('Empty Vitest shard')
    execute(shard.files, path.resolve(directory))
  } else if (command === 'summary') summarize(path.resolve(args[0]))
  else throw new Error('Expected baseline, shard or summary')
}
