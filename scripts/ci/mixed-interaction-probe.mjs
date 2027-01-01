import assert from 'node:assert/strict'
import { execFileSync, spawn, spawnSync } from 'node:child_process'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import path from 'node:path'
import { pathToFileURL } from 'node:url'

const api = path.resolve(import.meta.dirname, '../../backend/api')
const file = 'test/groupher_server/cms/tickets/mixed_interaction_test.exs'
const testName =
  "test a Post and a Doc comment share current users across two cards and enforce each source's roster grant"
const bootstrap = path.resolve(import.meta.dirname, 'mixed-interaction-bootstrap.exs')
const formatter = path.resolve(import.meta.dirname, '../testgraph/formatter.exs')

/** 诊断只保存固定身份、阶段和数值，不保存 SQL、参数、配置或异常文本。 */
export function markers(text, database) {
  const groups = { vms: [], start: [], phases: [], cases: [] }
  for (const line of text.split(/\r?\n/))
    for (const [prefix, key] of [
      ['MIXED_DIAG_VM ', 'vms'],
      ['MIXED_DIAG_START ', 'start'],
      ['MIXED_DIAG_PHASE ', 'phases'],
      ['MIXED_DIAG_CASE ', 'cases'],
    ]) {
      const at = line.indexOf(prefix)
      if (at < 0) continue
      const row = JSON.parse(line.slice(at + prefix.length))
      const safe = {}
      for (const [name, value] of Object.entries(row)) {
        if (
          ['sql_count', 'query_us', 'queue_us', 'decode_us', 'max_query_us', 'wall_us'].includes(
            name,
          ) &&
          Number.isFinite(value) &&
          value >= 0
        )
          safe[name] = value
        if (name === 'test') {
          assert.equal(value, testName)
          safe[name] = value
        }
        if (name === 'database') {
          assert.equal(value, database)
          safe[name] = value
        }
        if (name === 'system_pid') {
          assert.match(value, /^[0-9]+$/)
          safe[name] = value
        }
        if (name === 'phase') {
          assert(['publish_sources', 'drain', 'card_metrics'].includes(value))
          safe[name] = value
        }
        if (name === 'event') {
          assert(['start', 'finish'].includes(value))
          safe[name] = value
        }
      }
      if (key !== 'phases') assert.match(safe.system_pid, /^[0-9]+$/)
      if (key === 'start' || key === 'cases') {
        assert.equal(safe.database, database)
        assert.equal(safe.test, testName)
      }
      if (key === 'phases') {
        assert(['publish_sources', 'drain', 'card_metrics'].includes(safe.phase))
        assert(['start', 'finish'].includes(safe.event))
      }
      groups[key].push(safe)
    }
  const pending = []
  let valid = true
  for (const row of groups.phases) {
    if (row.event === 'start') pending.push(row.phase)
    else if (pending.pop() !== row.phase) valid = false
  }
  return {
    ...groups,
    unfinishedPhases: pending,
    phaseBalanced:
      valid &&
      pending.length === 0 &&
      ['publish_sources', 'drain', 'card_metrics'].every((phase) =>
        groups.phases.some((row) => row.phase === phase),
      ),
  }
}

/** 保留原生八片参数；隔离只跑一个真实文件且固定原失败种子，不改变超时。 */
export function testArguments(mode) {
  assert(['native', 'isolated'].includes(mode))
  return [
    '-r',
    bootstrap,
    '-r',
    formatter,
    '-S',
    'mix',
    'test',
    ...(mode === 'native' ? ['--partitions', '8'] : [file, '--seed', '23774']),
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

function command(args, env) {
  const started = performance.now()
  const r = spawnSync('elixir', args, {
    cwd: api,
    env,
    encoding: 'utf8',
    timeout: 30_000,
    maxBuffer: 2 * 1024 * 1024,
  })
  return { status: r.status, signal: r.signal, ms: Math.round(performance.now() - started) }
}

function target(database) {
  return `true = Mix.env() == :test; cfg = GroupherServer.Repo.config(); "localhost" = cfg[:hostname]; 5432 = cfg[:port]; ${JSON.stringify(database)} = cfg[:database]; true = is_nil(cfg[:url]); :down = Ecto.Adapters.Postgres.storage_status(cfg)`
}

function sample(database, elapsedMs) {
  const sql = `SELECT COALESCE(json_agg(json_build_object('state',state,'wait_event_type',wait_event_type,'wait_event',wait_event,'active_seconds',CASE WHEN state='active' THEN GREATEST(0,EXTRACT(EPOCH FROM clock_timestamp()-query_start)) ELSE 0 END,'blockers',cardinality(pg_blocking_pids(pid)))), '[]'::json) FROM pg_stat_activity WHERE datname='${database}' AND pid <> pg_backend_pid()`
  const r = spawnSync(
    'docker',
    [
      'exec',
      'groupher-postgres',
      'psql',
      '--no-psqlrc',
      '--username',
      'postgres',
      '--dbname',
      'postgres',
      '--tuples-only',
      '--no-align',
      '--command',
      sql,
    ],
    { encoding: 'utf8', timeout: 1200, maxBuffer: 128 * 1024 },
  )
  if (r.status !== 0) return { elapsedMs, unavailable: true }
  try {
    const sessions = JSON.parse(r.stdout.trim())
    assert(Array.isArray(sessions) && sessions.length <= 100)
    for (const row of sessions) {
      assert(
        [
          'active',
          'idle',
          'idle in transaction',
          'idle in transaction (aborted)',
          'fastpath function call',
          'disabled',
          null,
        ].includes(row.state),
      )
      for (const key of ['wait_event_type', 'wait_event'])
        assert(row[key] === null || /^[A-Za-z0-9_ ]{1,64}$/.test(row[key]))
      assert(Number.isFinite(row.active_seconds) && Number.isInteger(row.blockers))
    }
    return {
      elapsedMs,
      sessions: sessions.map(
        ({ state, wait_event_type, wait_event, active_seconds, blockers }) => ({
          state,
          wait_event_type,
          wait_event,
          active_seconds,
          blockers,
        }),
      ),
    }
  } catch {
    return { elapsedMs, unavailable: true }
  }
}

async function execute(mode) {
  assert(['native', 'isolated'].includes(mode))
  const env = process.env
  for (const [key, value] of Object.entries({
    GITHUB_ACTIONS: 'true',
    GITHUB_EVENT_NAME: 'pull_request',
    RUNNER_ENVIRONMENT: 'github-hosted',
    GITHUB_JOB: 'test',
    PR_NUMBER: '789',
    MIX_ENV: 'test',
  }))
    assert.equal(env[key], value)
  for (const key of ['GITHUB_RUN_ID', 'GITHUB_RUN_ATTEMPT'])
    assert.match(env[key], /^[1-9][0-9]{0,14}$/)
  for (const key of ['GITHUB_SHA', 'PR_HEAD']) assert.match(env[key], /^[a-f0-9]{40}$/)
  assert.equal(env.MIX_TEST_PARTITION, mode === 'native' ? '8' : '7')
  const git = (...args) => execFileSync('git', args, { cwd: api, encoding: 'utf8' }).trim()
  assert.equal(git('rev-parse', 'HEAD'), env.GITHUB_SHA)
  assert.equal(git('show', '-s', '--format=%P', 'HEAD').split(' ')[1], env.PR_HEAD)
  assert(git('show', '-s', '--format=%s', env.PR_HEAD).includes('[mixed-interaction-probe-v1]'))
  const database =
    mode === 'native'
      ? 'groupher_server_test_8'
      : `groupher_migration_smoke_mixed_${env.GITHUB_RUN_ID}_${env.GITHUB_RUN_ATTEMPT}`
  assert.match(database, /^[a-z0-9_]{1,63}$/)
  if (mode === 'native') assert.equal(env.TEST_DB_NAME, database)
  assert(path.isAbsolute(env.RUNNER_TEMP))
  const output = path.join(env.RUNNER_TEMP, `mixed-diag-${mode}`)
  mkdirSync(output, { mode: 0o700 })
  const eventPath =
    mode === 'native' ? env.TESTGRAPH_EVENTS : path.join(output, 'native-events-private.jsonl')
  assert(path.isAbsolute(eventPath))
  const childEnv = {
    ...env,
    TEST_DB_NAME: database,
    GROUPHER_MIXED_DIAG: '1',
    TESTGRAPH_API: api,
    TESTGRAPH_EVENTS: eventPath,
  }
  if (mode === 'isolated') delete childEnv.MIX_TEST_PARTITION
  const report = {
    schema: 1,
    run: env.GITHUB_RUN_ID,
    attempt: env.GITHUB_RUN_ATTEMPT,
    commit: env.GITHUB_SHA,
    mode,
    database,
    file,
    test: testName,
    seed: mode === 'isolated' ? 23774 : null,
    observations: [],
    nativeExit: null,
    fresh: false,
  }
  const save = () =>
    writeFileSync(path.join(output, 'result.json'), JSON.stringify(report, null, 2), {
      mode: 0o600,
    })
  let text = '',
    started = 0,
    timer
  save()
  try {
    if (mode === 'isolated') {
      report.preflight = command(
        ['-S', 'mix', 'run', '--no-start', '-e', target(database)],
        childEnv,
      )
      assert.equal(report.preflight.status, 0, 'fresh target guard')
      report.fresh = true
    }
    started = performance.now()
    const child = spawn('elixir', testArguments(mode), {
      cwd: api,
      env: childEnv,
      stdio: ['ignore', 'pipe', 'pipe'],
    })
    report.launcherPid = String(child.pid)
    const receive = (stream, chunk) => {
      stream.write(chunk)
      // 仅在内存临时取证，原始日志不会写入 artifact。
      if (text.length < 8 * 1024 * 1024) text += chunk.toString()
    }
    child.stdout.on('data', (chunk) => receive(process.stdout, chunk))
    child.stderr.on('data', (chunk) => receive(process.stderr, chunk))
    timer = setInterval(
      () => report.observations.push(sample(database, Math.round(performance.now() - started))),
      2000,
    )
    const result = await new Promise((resolve) => {
      child.on('error', () => resolve({ status: null, signal: 'spawn-error' }))
      child.on('close', (status, signal) => resolve({ status, signal }))
    })
    clearInterval(timer)
    report.nativeExit = result.status ?? 1
    report.signal = result.signal
    report.executionMs = Math.round(performance.now() - started)
    const seed = text.match(/Running ExUnit with seed: ([0-9]+)/)
    if (seed) report.seed = Number(seed[1])
    try {
      report.diagnostics = markers(text, database)
      const events = readFileSync(eventPath, 'utf8').trim().split('\n').map(JSON.parse)
      report.suiteFinished = events.filter((row) => row.suite).length === 1
      report.targetEvents = events
        .filter((row) => row.file === file && row.name)
        .map(({ module, name, status, durationUs }) => ({ module, name, status, durationUs }))
      report.systemPid = report.diagnostics.vms[0]?.system_pid
      report.diagnosticComplete =
        report.diagnostics.start.length === 1 &&
        report.diagnostics.cases.length === 1 &&
        report.diagnostics.vms.length === 1 &&
        report.diagnostics.start[0].system_pid === report.systemPid &&
        report.diagnostics.cases[0].system_pid === report.systemPid
      if (mode === 'isolated') {
        assert.equal(report.seed, 23774)
        assert.equal(events.filter((row) => row.name).length, 1)
        assert.equal(report.targetEvents.length, 1)
        assert.equal(report.targetEvents[0].name, testName)
        assert.equal(
          report.targetEvents[0].module,
          'GroupherServer.Test.CMS.Tickets.MixedInteractionTest',
        )
        assert.equal(report.targetEvents[0].status, 'passed')
        assert(
          report.suiteFinished && report.diagnosticComplete && report.diagnostics.phaseBalanced,
        )
      }
    } catch {
      report.observationError = 'incomplete-diagnostic-evidence'
    }
  } catch {
    report.observationError = 'isolated-target-or-execution-failed'
  } finally {
    if (timer) clearInterval(timer)
    if (report.fresh) report.cleanup = command(['-S', 'mix', 'ecto.drop', '--quiet'], childEnv)
    // 私有 formatter 中间文件不作为上传证据；仅保存目标身份白名单。
    if (mode === 'isolated') {
      const { rmSync } = await import('node:fs')
      rmSync(eventPath, { force: true })
    }
    save()
  }
  if (mode === 'native') process.exitCode = report.nativeExit ?? 1
  else
    process.exitCode =
      report.nativeExit === 0 && !report.observationError && report.cleanup?.status === 0 ? 0 : 1
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href)
  await execute(process.argv[2])
