import { spawnSync, execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { cpus, arch, platform } from 'node:os'
import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const root = fileURLToPath(new URL('../../', import.meta.url))
const config = 'frontend/core/vitest.config.mts'
const workspacePrefixes = [
  'frontend/apply/',
  'frontend/community/',
  'frontend/workspace/',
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

/** 在仓库根目录用共享配置运行 Vitest，并返回子进程退出码。 */
export function vitest(args, env = process.env) {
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
    const cases = test.assertionResults.map((row) => [row.fullName, row.status]).sort()
    return {
      file: relativeFile(test.name),
      status: test.status,
      durationMs,
      cases: {
        count: cases.length,
        digest: createHash('sha256').update(JSON.stringify(cases)).digest('hex'),
      },
    }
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
export function affectedFiles(
  files,
  nativeFiles,
  changed,
  nativeSucceeded,
  directTestProbe = false,
) {
  if (!nativeSucceeded) return { files, reason: 'native-selection-failed' }
  // 单文件历史实验只观察该测试，不改变普通选择或共享输入的完整验证义务。
  if (
    directTestProbe &&
    changed.length === 1 &&
    files.includes(changed[0]) &&
    nativeFiles.includes(changed[0])
  ) {
    return { files: changed, reason: 'direct-test-probe-only' }
  }
  const workspaces = new Set()
  for (const file of changed) {
    if (file.startsWith('docs/') || /^README\.md$/.test(file)) continue
    const workspace = workspacePrefixes.find((prefix) => file.startsWith(prefix))
    if (
      !workspace ||
      !/\.[cm]?[tj]sx?$/.test(file) ||
      /(^|\/)([^/]+\.config\.[^/]+|vitest\.setup\.[^/]+|[^/]+\.gen\.[^/]+|__generated__|generated)(\/|$)/.test(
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
  const nativeReport = read(report)
  const results = fileResults(nativeReport).map((row) => ({
    ...row,
    durationMs: timing.get(row.file)?.durationMs || row.durationMs,
    timingMissing: !timing.has(row.file),
    phases: timing.get(row.file)?.phases,
    workerId: timing.get(row.file)?.workerId,
  }))
  const output = {
    run: { id: process.env.GITHUB_RUN_ID, attempt: process.env.GITHUB_RUN_ATTEMPT },
    status,
    commit: execFileSync('git', ['rev-parse', 'HEAD'], { cwd: root, encoding: 'utf8' }).trim(),
    durationMs: Date.now() - start,
    tests: {
      total: nativeReport.numTotalTests,
      passed: nativeReport.numPassedTests,
      failed: nativeReport.numFailedTests,
      skipped: nativeReport.numPendingTests + nativeReport.numTodoTests,
    },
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

/** 合并基线以来的已跟踪变更和当前未被忽略的新文件。 */
export function changedPaths(base) {
  const gitPaths = (args) =>
    execFileSync('git', args, { cwd: root, encoding: 'utf8' }).split('\0').filter(Boolean)
  return sorted([
    ...gitPaths(['diff', '--no-renames', '--name-only', '-z', base]),
    ...gitPaths(['ls-files', '--others', '--exclude-standard', '-z']),
  ])
}

/** 枚举共享套件，把原生候选扩展至宿主工作区。未指定基线时仅生成清单。 */
export function selectionPlan(base, directory, changes) {
  mkdirSync(directory, { recursive: true })
  const allFile = path.join(directory, 'files.json')
  const nativeFile = path.join(directory, 'native.json')
  if (vitest(['list', '--filesOnly', '--json', allFile]))
    throw new Error('Unable to enumerate Vitest files')
  const files = sorted(read(allFile).map(({ file }) => relativeFile(file)))
  let changed = []
  let nativeFiles = []
  let affected = { files, reason: 'inventory-only' }
  if (base) {
    changed = changes ?? changedPaths(base)
    const nativeStatus = vitest(['list', '--changed', base, '--filesOnly', '--json', nativeFile])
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
    affected = uncertain
      ? { files, reason: 'dynamic-or-missing-input' }
      : affectedFiles(files, nativeFiles, changed, nativeSucceeded)
  }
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
    changed,
    nativeFiles: sorted(nativeFiles),
    affected,
  }
  return plan
}

function baseline(base, directory) {
  const plan = selectionPlan(base, directory)
  const full = execute([], directory)
  const timings = Object.fromEntries(full.results.map(({ file, durationMs }) => [file, durationMs]))
  plan.timings = timings
  plan.partitions = { 4: balance(plan.files, timings, 4), 8: balance(plan.files, timings, 8) }
  write(path.join(directory, 'plan.json'), plan)
  return plan
}

function ciPlan(base, directory, historyFile) {
  const started = performance.now()
  const plan = selectionPlan(base, directory)
  const trusted = process.env.CI_RUNTIME_PLAN ? JSON.parse(process.env.CI_RUNTIME_PLAN) : null
  const targets = trusted?.targets?.vitest ?? ['full-suite']
  if (!Array.isArray(targets) || !targets.length) throw Error('缺少 Vitest 计划目标')
  const nativeInventoryDigest = createHash('sha256').update(JSON.stringify(plan.files)).digest('hex')
  if (trusted?.frontendEvidence?.nativeFiles && JSON.stringify(plan.files) !== JSON.stringify(trusted.frontendEvidence.nativeFiles)) throw Error('受信依赖图与原生Vitest完整根清单不一致')
  plan.selection = { scope: 'full-suite', files: [...plan.files], planTargets: targets, nativeInventoryDigest }
  if (!targets.includes('full-suite')) {
    if (targets.some((file) => !plan.files.includes(file) || !/\.test\.[cm]?[tj]sx?$/.test(file)))
      throw Error('Vitest 计划包含未知或非测试文件')
    if (plan.nativeFiles.some((file) => !targets.includes(file))) throw Error('原生Vitest发现受信计划外的消费者')
    plan.inventory = [...plan.files]
    plan.files = sorted(targets)
    plan.affected = { files: [...plan.files], reason: trusted?.frontendEvidence ? 'trusted-production-impact-files' : 'trusted-direct-test-changes' }
    plan.selection = { scope: 'files', files: [...plan.files], planTargets: targets, nativeInventoryDigest }
  }
  plan.prBase = process.env.PR_BASE || null
  plan.run = { id: process.env.GITHUB_RUN_ID, attempt: process.env.GITHUB_RUN_ATTEMPT }
  plan.discoveryMs = Math.round(performance.now() - started)
  plan.installMs = process.env.VITEST_INSTALL_MS ? Number(process.env.VITEST_INSTALL_MS) : null
  const history = read(historyFile)
  const timings = Object.fromEntries(
    Object.entries(history.timings).filter(([, ms]) => Number.isFinite(ms) && ms > 0),
  )
  const compatible = ['bun', 'vitest', 'platform', 'arch', 'cpuCount', 'workerCount'].every(
    (key) => history.versions[key] === plan.versions[key],
  )
  plan.timings = timings
  plan.history = { versions: history.versions, compatible }
  plan.shardCount = Number(process.env.VITEST_SHARDS || 4)
  if (!Number.isInteger(plan.shardCount) || plan.shardCount < 1 || plan.shardCount > 8)
    throw Error('无效 Vitest 分片数量')
  plan.partitions = { [plan.shardCount]: balance(plan.files, timings, plan.shardCount) }
  write(path.join(directory, 'plan.json'), plan)
  console.log(
    'Vitest plan',
    plan.files.length,
    'files;',
    plan.affected.files.length,
    'affected (report only)',
  )
}

/** Reconcile strict full execution against the exact test file plan and report affected-test misses. */
export function verifyFullPlan(plan, records) {
  const count = plan.shardCount ?? 4
  const expected = new Set(plan.files)
  const counts = new Map()
  const failures = new Set()
  const errors = []
  for (const [index, record] of records.entries()) {
    const assigned = new Set(plan.partitions[count].shards[index]?.files || [])
    const actual = new Set(record.results.map((result) => result.file))
    if (record.status !== 0) errors.push(`Shard ${index + 1} exited with status ${record.status}`)
    for (const file of assigned) {
      if (!actual.has(file)) errors.push(`Shard ${index + 1} omitted ${file}`)
    }
    for (const result of record.results) {
      counts.set(result.file, (counts.get(result.file) || 0) + 1)
      if (!assigned.has(result.file))
        errors.push(`Shard ${index + 1} ran unassigned file ${result.file}`)
      if (result.status === 'failed') failures.add(result.file)
    }
  }
  for (const file of expected) {
    if (counts.get(file) !== 1)
      errors.push(`Expected ${file} exactly once, got ${counts.get(file) || 0}`)
  }
  for (const file of counts.keys()) {
    if (!expected.has(file)) errors.push(`Unexpected file ${file}`)
  }
  if (records.length !== count) errors.push(`Expected ${count} shards, got ${records.length}`)
  if (failures.size) errors.push(`${failures.size} failed test files`)
  const affected = new Set(plan.affected.files)
  const fullFailed = sorted(failures)
  const executed = records.flatMap((record) => record.results)
  const testCounts = Object.fromEntries(
    ['total', 'passed', 'failed', 'skipped'].map((key) => [
      key,
      records.reduce((sum, record) => sum + (record.tests?.[key] || 0), 0),
    ]),
  )
  return {
    testCounts,
    totalFiles: plan.files.length,
    executedFiles: counts.size,
    affectedCount: affected.size,
    affectedReason: plan.affected.reason,
    fullFailed,
    missedFailures: fullFailed.filter((file) => !affected.has(file)),
    affectedObservedMs: executed
      .filter((result) => affected.has(result.file))
      .reduce((sum, result) => sum + result.durationMs, 0),
    fullObservedMs: executed.reduce((sum, result) => sum + result.durationMs, 0),
    affectedEstimatedMs: plan.affected.files.reduce(
      (sum, file) => sum + (plan.timings[file] || plan.partitions[count].fallbackMs),
      0,
    ),
    fullEstimatedMs: plan.files.reduce(
      (sum, file) => sum + (plan.timings[file] || plan.partitions[count].fallbackMs),
      0,
    ),
    errors,
  }
}

/** 同run的不变文件计划可复用已成功旧片；退出失败仍由原生核销拒绝。 */
export function compatibleRun(run, expected) {
  return (
    run?.id === expected.id &&
    /^\d+$/.test(run.attempt ?? '') &&
    Number(run.attempt) >= 1 &&
    Number(run.attempt) <= Number(expected.attempt)
  )
}

async function verify(directory) {
  const plan = read(path.join(directory, 'plan.json'))
  const count = plan.shardCount ?? 4
  const records = Array.from({ length: count }, (_, index) =>
    read(path.join(directory, `shard-${count}-${index + 1}/result.json`)),
  )
  const report = verifyFullPlan(plan, records)
  if (process.env.GITHUB_RUN_ID) {
    const expectedRun = { id: process.env.GITHUB_RUN_ID, attempt: process.env.GITHUB_RUN_ATTEMPT }
    if (!compatibleRun(plan.run, expectedRun))
      report.errors.push('Plan belongs to a different run or future attempt')
    for (const record of records) {
      if (!compatibleRun(record.run, expectedRun) || record.commit !== plan.versions.commit)
        report.errors.push('Test results belong to a different run, revision or future attempt')
    }
  }
  const preparation = []
  for (let index = 1; index <= count; index++) {
    const shardPlan = read(path.join(directory, `shard-${count}-${index}/plan.json`))
    preparation.push({ installMs: shardPlan.installMs, discoveryMs: shardPlan.discoveryMs })
    if (
      shardPlan.versions.commit !== plan.versions.commit ||
      JSON.stringify(shardPlan.files) !== JSON.stringify(plan.files) ||
      JSON.stringify(shardPlan.partitions[count]) !== JSON.stringify(plan.partitions[count])
    ) {
      report.errors.push(`Shard ${index} used a different full-suite plan`)
    }
  }
  const probePath = path.join(directory, `shard-${count}-1/probe.json`)
  if (existsSync(probePath)) {
    const { reconcile } = await import('../testgraph/vitest-probe.mjs')
    const result = path.join(directory, `shard-${count}-1/probe/result.json`)
    const evidence = reconcile(
      plan,
      records,
      read(probePath),
      existsSync(result) ? read(result) : null,
    )
    report.testgraph = {
      ...evidence,
      preparation,
      prBase: plan.prBase,
      fullTests: report.testCounts,
      fullFiles: report.executedFiles,
      fullErrors: [...report.errors],
      fullFailed: report.fullFailed,
    }
    report.errors.push(...evidence.errors)
  }
  if (process.env.REQUIRE_PROBE === 'true' && !report.testgraph)
    report.errors.push('Missing TestGraph evidence')
  const results = records.flatMap((record) => record.results)
  const timingMissing = results
    .filter((result) => result.timingMissing)
    .map((result) => result.file)
  const runnerMismatch = records.filter(
    (record) =>
      !record.runtime ||
      ['bun', 'platform', 'arch', 'cpuCount', 'workerCount'].some(
        (key) => record.runtime[key] !== plan.versions[key],
      ),
  ).length
  const history = {
    versions: plan.versions,
    timings: Object.fromEntries(results.map(({ file, durationMs }) => [file, durationMs])),
  }
  write(path.join(directory, 'summary.json'), {
    mode: 'full-with-affected-report',
    versions: plan.versions,
    base: plan.base,
    history: plan.history,
    ...report,
    timingMissing,
    runnerMismatch,
  })
  if (report.errors.length === 0 && timingMissing.length === 0 && runnerMismatch === 0) {
    write(path.join(directory, 'history.json'), history)
  }
  console.log(JSON.stringify(report, null, 2))
  if (report.errors.length) process.exitCode = 1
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
  else if (command === 'plan')
    ciPlan(
      args[0] === '--inventory-only' ? null : args[0],
      path.resolve(args[1]),
      path.resolve(args[2]),
    )
  else if (command === 'shard' || command === 'ci-shard') {
    const [planFile, count, index, directory] = args
    const plan = read(planFile)
    const shard = plan.partitions[count].shards[Number(index) - 1]
    if (!shard.files.length) throw new Error('Empty Vitest shard')
    const result = execute(shard.files, path.resolve(directory))
    if (command === 'ci-shard') process.exitCode = result.status
  } else if (command === 'ci-probe') {
    const { probe } = await import('../testgraph/vitest-probe.mjs')
    process.exitCode = probe(path.resolve(args[0]), vitest, execute, affectedFiles)
  } else if (command === 'summary') summarize(path.resolve(args[0]))
  else if (command === 'verify') await verify(path.resolve(args[0]))
  else throw new Error('Expected baseline, plan, shard, ci-shard, verify or summary')
}
