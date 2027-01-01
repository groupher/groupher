import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { execFileSync, spawnSync } from 'node:child_process'
import { readFileSync, writeFileSync } from 'node:fs'
import path from 'node:path'
import { pathToFileURL } from 'node:url'

const api = path.resolve(import.meta.dirname, '../../backend/api')
export const baselinePath = path.resolve(import.meta.dirname, 'backend-balance-baseline.json')
/** 对协议原始字节或约定 JSON 文本计算 SHA-256。 */
export const hash = (value) => createHash('sha256').update(value).digest('hex')
const sorted = (values) => [...values].sort()
const safePath = (value) =>
  typeof value === 'string' &&
  /^(test|dev\/seed\/__test__|dev\/seed\/cases\/__test__)\/.+_test\.exs$/.test(value) &&
  !value.split('/').some((x) => x === '..' || x === '.') &&
  !/[\n\r\\]/.test(value)

/** 校验固定 R26 全量基线的路径、数量、预测耗时与源码摘要。 */
export function validateBaseline(baseline) {
  assert.equal(baseline.schema, 1)
  assert.equal(baseline.files.length, 807)
  assert.equal(new Set(baseline.files.map((row) => row.file)).size, 807)
  assert.deepEqual(
    baseline.files.map((row) => row.file),
    sorted(baseline.files.map((row) => row.file)),
  )
  for (const row of baseline.files) {
    assert(safePath(row.file))
    assert.match(row.sha256, /^[a-f0-9]{64}$/)
    for (const key of ['passed', 'skipped', 'excluded', 'durationUs'])
      assert(Number.isSafeInteger(row[key]) && row[key] >= 0)
  }
}

/** 历史只决定分配；执行范围必须逐路径、逐源码 hash 命中独立基线。 */
export function plan(baseline, discovery) {
  validateBaseline(baseline)
  assert.equal(discovery.schema, 1)
  const manifest = discovery.files.map((row) => row.file)
  if (JSON.stringify(manifest) !== JSON.stringify(baseline.files.map((row) => row.file)))
    return { mode: 'native-fallback', reason: 'manifest-mismatch' }
  if (!discovery.files.every((row, index) => row.sha256 === baseline.files[index].sha256))
    return { mode: 'native-fallback', reason: 'source-mismatch' }
  const sizes = Array.from(
    { length: 8 },
    (_, i) => Math.floor(manifest.length / 8) + (i < manifest.length % 8 ? 1 : 0),
  )
  const assigned = sizes.map(() => [])
  const loads = sizes.map(() => 0)
  for (const row of [...baseline.files].sort(
    (a, b) => b.durationUs - a.durationUs || a.file.localeCompare(b.file, 'en'),
  )) {
    const candidates = sizes.map((_, i) => i).filter((i) => assigned[i].length < sizes[i])
    const index = candidates.reduce((a, b) => (loads[a] <= loads[b] ? a : b))
    assigned[index].push(row.file)
    loads[index] += row.durationUs
  }
  assigned.forEach((rows) => rows.sort())
  assert.deepEqual(sorted(assigned.flat()), manifest)
  return {
    mode: 'balanced',
    reason: 'enabled',
    manifest,
    assigned,
    discoveryHash: hash(JSON.stringify(manifest)),
    planHash: hash(JSON.stringify(assigned)),
  }
}

/** 从真实原生 formatter 事件保留完整身份、状态及唯一完成标志。 */
export function actual(events) {
  const suites = events.filter((row) => row.suite)
  const cases = events.filter((row) => row.name)
  const identities = new Set()
  const files = new Map()
  for (const row of cases) {
    assert(safePath(row.file) && typeof row.module === 'string' && typeof row.name === 'string')
    assert(['passed', 'skipped', 'excluded', 'failed', 'unknown'].includes(row.status))
    const identity = JSON.stringify([row.file, row.module, row.name])
    assert(!identities.has(identity))
    identities.add(identity)
    const file = files.get(row.file) ?? {
      file: row.file,
      passed: 0,
      skipped: 0,
      excluded: 0,
      failed: 0,
      unknown: 0,
      tests: [],
    }
    file[row.status]++
    file.tests.push({ module: row.module, name: row.name, status: row.status })
    files.set(row.file, file)
  }
  return {
    suiteFinished: suites.length === 1,
    actual: [...files.values()].sort((a, b) => a.file.localeCompare(b.file, 'en')),
  }
}

/** 均衡只改变显式文件分配；回退保留原生八片命令和正式参数。 */
export function argumentsFor(selection, partition) {
  const files =
    selection.mode === 'balanced' ? selection.assigned[partition - 1] : ['--partitions', '8']
  return [
    '-r',
    path.resolve(import.meta.dirname, '../testgraph/formatter.exs'),
    '-S',
    'mix',
    'test',
    ...files,
    '--exclude',
    'skip_ci',
    '--max-cases',
    '8',
    '--max-failures',
    '1',
    '--formatter',
    'ExUnit.CLIFormatter',
    '--formatter',
    'TestGraph.Formatter',
  ]
}

function execute() {
  const env = process.env
  assert.equal(env.GITHUB_ACTIONS, 'true')
  assert.equal(env.GITHUB_EVENT_NAME, 'pull_request')
  assert.equal(env.PR_NUMBER, '789')
  assert.equal(env.MIX_ENV, 'test')
  assert.equal(env.RUNNER_ENVIRONMENT, 'github-hosted')
  assert.match(env.GITHUB_SHA, /^[a-f0-9]{40}$/)
  assert.match(env.PR_HEAD, /^[a-f0-9]{40}$/)
  assert.match(env.GITHUB_RUN_ID, /^[0-9]+$/)
  assert.match(env.GITHUB_RUN_ATTEMPT, /^[0-9]+$/)
  const partition = Number(env.MIX_TEST_PARTITION)
  assert(Number.isInteger(partition) && partition >= 1 && partition <= 8)
  assert.equal(env.TEST_DB_NAME, `groupher_server_test_${partition}`)
  assert(path.isAbsolute(env.RUNNER_TEMP))
  assert(path.isAbsolute(env.TESTGRAPH_EVENTS))
  const git = (...args) => execFileSync('git', args, { cwd: api, encoding: 'utf8' }).trim()
  assert.equal(git('rev-parse', 'HEAD'), env.GITHUB_SHA)
  assert.equal(git('show', '-s', '--format=%P', 'HEAD').split(' ')[1], env.PR_HEAD)
  assert(git('show', '-s', '--format=%s', env.PR_HEAD).includes('[backend-balance-v1]'))
  const bytes = readFileSync(baselinePath)
  let selection = { mode: 'native-fallback', reason: 'discovery-failed' }
  try {
    const baseline = JSON.parse(bytes)
    validateBaseline(baseline)
    const result = spawnSync(
      'elixir',
      [path.resolve(import.meta.dirname, 'backend-balance-discover.exs')],
      { cwd: api, env, encoding: 'utf8', timeout: 15_000, maxBuffer: 2 * 1024 * 1024 },
    )
    if (result.status === 0) {
      const lines = result.stdout
        .split(/\r?\n/)
        .filter((line) => line.startsWith('BACKEND_BALANCE_DISCOVERY '))
      assert.equal(lines.length, 1)
      selection = plan(baseline, JSON.parse(lines[0].slice('BACKEND_BALANCE_DISCOVERY '.length)))
    }
  } catch {
    selection = { mode: 'native-fallback', reason: 'planning-failed' }
  }
  const report = {
    schema: 1,
    run: env.GITHUB_RUN_ID,
    attempt: env.GITHUB_RUN_ATTEMPT,
    commit: env.GITHUB_SHA,
    partition,
    baselineHash: hash(bytes),
    discoveryHash: selection.discoveryHash ?? null,
    planHash: selection.planHash ?? null,
    mode: selection.mode,
    reason: selection.reason,
    manifest: selection.manifest ?? null,
    assigned: selection.mode === 'balanced' ? selection.assigned[partition - 1] : null,
    actual: [],
    suiteFinished: false,
    outcome: 'failure',
    exit: 1,
  }
  const output = path.join(env.RUNNER_TEMP, 'backend-balance-report.json')
  const save = () => writeFileSync(output, JSON.stringify(report, null, 2), { mode: 0o600 })
  save()
  console.log(
    JSON.stringify({
      backendBalance: report.mode,
      reason: report.reason,
      partition,
      planHash: report.planHash,
    }),
  )
  const result = spawnSync('elixir', argumentsFor(selection, partition), {
    cwd: api,
    env,
    stdio: 'inherit',
  })
  report.exit = result.status ?? 1
  try {
    const events = readFileSync(env.TESTGRAPH_EVENTS, 'utf8').trim().split('\n').map(JSON.parse)
    Object.assign(report, actual(events))
    if (!report.suiteFinished || report.actual.some((row) => row.failed || row.unknown))
      report.exit = 1
    if (selection.mode === 'balanced') {
      assert.deepEqual(
        sorted(report.actual.map((row) => row.file)),
        selection.assigned[partition - 1],
      )
      const baseline = JSON.parse(bytes)
      for (const row of report.actual) {
        const expected = baseline.files.find((file) => file.file === row.file)
        for (const key of ['passed', 'skipped', 'excluded']) assert.equal(row[key], expected[key])
      }
    }
  } catch {
    report.exit = 1
    report.validationError = 'native-result-mismatch'
  }
  report.outcome = report.exit === 0 ? 'success' : 'failure'
  save()
  process.exitCode = report.exit
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) execute()
