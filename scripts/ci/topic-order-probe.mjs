import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import { closeSync, mkdirSync, openSync, readFileSync, realpathSync, writeFileSync } from 'node:fs'
import path from 'node:path'
import { pathToFileURL } from 'node:url'

export const marker = '[topic-order-v1]'
const api = path.resolve(import.meta.dirname, '../../backend/api')
const file = 'test/groupher_server_web/query/accounts/topic_inbox_joint_test.exs'
const moduleName = 'GroupherServer.Test.Query.Accounts.TopicInboxJointTest'
const first = 'test 首发跨页以条件身份续领，原范围与两个收件人各自去重'
const recovery = 'test 普通恢复按原话题跨页处理，标签挂起且撤订重订不补收'
export const orders = [
  { seed: 0, expected: [first, recovery] },
  { seed: 1, expected: [recovery, first] },
]
const git = (...args) => execFileSync('git', args, { cwd: api, encoding: 'utf8' }).trim()
const elapsed = (started) => Math.round(performance.now() - started)

/** 仅允许指定 PR 的原生 test runner，数据库名复用既有 drop guard 前缀。 */
export function context(env) {
  for (const [name, value] of Object.entries({
    GITHUB_ACTIONS: 'true',
    GITHUB_EVENT_NAME: 'pull_request',
    RUNNER_ENVIRONMENT: 'github-hosted',
    GITHUB_JOB: 'test',
    MIX_ENV: 'test',
    PR_NUMBER: '789',
  }))
    assert.equal(env[name], value, name)
  for (const name of ['GITHUB_RUN_ID', 'GITHUB_RUN_ATTEMPT'])
    assert.match(env[name], /^[1-9][0-9]{0,14}$/)
  for (const name of ['GITHUB_SHA', 'PR_HEAD']) assert.match(env[name], /^[0-9a-f]{40}$/)
  assert(path.isAbsolute(env.RUNNER_TEMP))
  const databases = orders.map(
    ({ seed }) =>
      `groupher_migration_smoke_topic_${env.GITHUB_RUN_ID}_${env.GITHUB_RUN_ATTEMPT}_${seed}`,
  )
  assert(databases.every((database) => database.length <= 63))
  return {
    run: env.GITHUB_RUN_ID,
    attempt: env.GITHUB_RUN_ATTEMPT,
    commit: env.GITHUB_SHA,
    prHead: env.PR_HEAD,
    temp: env.RUNNER_TEMP,
    databases,
  }
}

const markers = (text, prefix) =>
  text.split(/\r?\n/).flatMap((line) => {
    const index = line.indexOf(prefix)
    return index < 0 ? [] : [JSON.parse(line.slice(index + prefix.length).trim())]
  })

/** 原生结果和开始/最终诊断必须都显示固定两例、真实顺序与实际目标库。 */
export function reconcile(text, events, order, database) {
  const starts = markers(text, 'TOPIC_ORDER_START ')
  const diagnostics = markers(text, 'TOPIC_CASE_DIAG ')
  const phases = markers(text, 'TOPIC_PHASE_DIAG ')
  assert.deepEqual(
    starts.map((row) => row.test),
    order.expected,
    'actual start order',
  )
  assert.deepEqual(
    diagnostics.map((row) => row.test),
    order.expected,
    'actual completion order',
  )
  assert(
    starts.every((row) => row.database === database && /^[0-9]+$/.test(row.system_pid)),
    'actual test database and VM',
  )
  const pids = [...new Set(starts.map((row) => row.system_pid))]
  assert.equal(pids.length, 1)
  const cases = events.filter((row) => row.name)
  assert.equal(events.filter((row) => row.suite).length, 1)
  assert.equal(cases.length, 10)
  assert.deepEqual(
    cases.map((row) => row.name).sort(),
    [
      ...orders[0].expected,
      'test 原话题交接进入本人列表和摘要，读后退订保留历史',
      'test 同一原 P1 经 Gate 隐藏再恢复后，原已读行重新可见',
      'test 启动快照通过真实 P1 与本人命令驱动话题投影和撤销',
      'test 真实话题消费提交 matched 后即时唤醒，重放不重复登记',
      'test 恢复保留已确认的暂停话题理由并交付仍有效的同发生理由',
      'test 恢复排队后原绑定关闭时，话题工作终结且不换范围',
      'test 到达原截止后恢复不会登记话题首页',
      'test 原 P1 未登记话题路由，恢复后启用也不补排话题',
    ].sort(),
    'fixed full module identities',
  )
  assert(cases.every((row) => row.file === file && row.module === moduleName))
  const passed = cases.filter((row) => row.status === 'passed')
  assert.deepEqual(
    passed.map((row) => row.name),
    order.expected,
    'native finished order',
  )
  assert.equal(cases.filter((row) => row.status === 'excluded').length, 8)
  assert.equal(cases.filter((row) => !['passed', 'excluded'].includes(row.status)).length, 0)
  for (const name of order.expected)
    assert(
      phases.some((row) => row.test === name),
      'phase diagnostics per selected test',
    )
  assert(phases.every((row) => order.expected.includes(row.test) && typeof row.phase === 'string'))
  const numeric = [
    'case_line',
    'wall_us',
    'foreground_sql_count',
    'query_us',
    'queue_us',
    'decode_us',
    'deadline_sleep_us',
    'unattributed_wall_us',
    'depth',
    'recipient_slot',
    'write_index',
  ]
  const clean = (row) =>
    Object.fromEntries(
      Object.entries(row).filter(
        ([key, value]) =>
          (numeric.includes(key) && Number.isFinite(value)) ||
          (key === 'test' && order.expected.includes(value)) ||
          (['phase', 'parent_phase'].includes(key) &&
            (value === null || /^[a-z_]+$/.test(value))) ||
          (key === 'first_write' && typeof value === 'boolean'),
      ),
    )
  return {
    passed: 2,
    excluded: 8,
    systemPid: pids[0],
    starts: starts.map(({ test, case_line }) => ({ test, case_line })),
    diagnostics: diagnostics.map(clean),
    phases: phases.map(clean),
    native: passed.map(({ name, status, durationUs }) => ({ name, status, durationUs })),
  }
}

function command(args, env, log, timeout) {
  const fd = openSync(log, 'wx', 0o600)
  const started = performance.now()
  try {
    const result = spawnSync('elixir', args, { cwd: api, env, stdio: ['ignore', fd, fd], timeout })
    return {
      args,
      pid: result.pid,
      status: result.status,
      signal: result.signal,
      error: result.error?.code,
      ms: elapsed(started),
    }
  } finally {
    closeSync(fd)
  }
}

function checkTarget(database, fresh) {
  return `true = Mix.env() == :test; cfg = GroupherServer.Repo.config(); "localhost" = cfg[:hostname]; 5432 = cfg[:port]; ${JSON.stringify(database)} = cfg[:database]; true = is_nil(cfg[:url])${fresh ? '; :down = Ecto.Adapters.Postgres.storage_status(cfg)' : ''}`
}

function execute() {
  const identity = context(process.env)
  assert.equal(git('rev-parse', 'HEAD'), identity.commit)
  assert.equal(git('show', '-s', '--format=%P', 'HEAD').split(' ')[1], identity.prHead)
  assert(git('show', '-s', '--format=%s', identity.prHead).includes(marker), 'explicit head marker')
  const blob = git('rev-parse', identity.commit + ':backend/api/' + file)
  assert.equal(git('hash-object', file), blob)
  const output = path.join(
    realpathSync(identity.temp),
    `topic-order-${identity.run}-${identity.attempt}`,
  )
  mkdirSync(output, { mode: 0o700 })
  const report = {
    ...identity,
    sourceBlob: blob,
    file,
    scope: 'two selected tests only; formal native full gate retained',
    orders: [],
  }
  const save = () =>
    writeFileSync(path.join(output, 'result.json'), JSON.stringify(report, null, 2), {
      mode: 0o600,
    })
  const raw = path.join(
    realpathSync(identity.temp),
    `topic-order-private-${identity.run}-${identity.attempt}`,
  )
  mkdirSync(raw, { mode: 0o700 })
  save()
  for (const [index, order] of orders.entries()) {
    const database = identity.databases[index]
    const env = { ...process.env, MIX_ENV: 'test', TEST_DB_NAME: database }
    delete env.MIX_TEST_PARTITION
    delete env.GROUPHER_TOPIC_ORDER_DIAG
    const row = { seed: order.seed, expected: order.expected, database, fresh: false }
    report.orders.push(row)
    save()
    try {
      row.preflight = command(
        ['-S', 'mix', 'run', '--no-start', '-e', checkTarget(database, true)],
        env,
        path.join(raw, `seed-${order.seed}.preflight.log`),
        30_000,
      )
      assert.equal(row.preflight.status, 0, 'fresh database and target guard')
      row.fresh = true
      const eventPath = path.join(raw, `seed-${order.seed}.events.jsonl`)
      const log = path.join(raw, `seed-${order.seed}.test.log`)
      const args = [
        '-r',
        path.resolve(import.meta.dirname, 'topic-order-bootstrap.exs'),
        '-r',
        path.resolve(import.meta.dirname, '../testgraph/formatter.exs'),
        '-S',
        'mix',
        'test',
        file,
        '--only',
        'topic_order_probe',
        '--exclude',
        'skip_ci',
        '--max-failures',
        '1',
        '--max-cases',
        '1',
        '--trace',
        '--seed',
        String(order.seed),
        '--formatter',
        'ExUnit.CLIFormatter',
        '--formatter',
        'TestGraph.Formatter',
      ]
      row.execution = command(
        args,
        { ...env, GROUPHER_TOPIC_ORDER_DIAG: '1', TESTGRAPH_API: api, TESTGRAPH_EVENTS: eventPath },
        log,
        120_000,
      )
      assert.equal(row.execution.status, 0, 'native isolated tests')
      const events = readFileSync(eventPath, 'utf8').trim().split('\n').map(JSON.parse)
      row.result = reconcile(readFileSync(log, 'utf8'), events, order, database)
      assert.equal(git('hash-object', file), blob, 'test source drift')
    } catch {
      row.error = 'isolated probe validation failed; inspect structured status and counts'
    } finally {
      if (row.fresh) {
        row.cleanup = command(
          ['-S', 'mix', 'ecto.drop', '--quiet'],
          env,
          path.join(raw, `seed-${order.seed}.cleanup.log`),
          30_000,
        )
        if (row.cleanup.status !== 0) row.cleanupError = 'isolated database cleanup failed'
      }
      save()
    }
  }
  const pids = report.orders.map((row) => row.result?.systemPid).filter(Boolean)
  report.complete =
    report.orders.every((row) => row.result && !row.error && !row.cleanupError) &&
    pids.length === 2 &&
    new Set(pids).size === 2
  save()
  console.log(
    JSON.stringify({
      complete: report.complete,
      results: report.orders.map(({ seed, database, result, error }) => ({
        seed,
        database,
        passed: result?.passed,
        excluded: result?.excluded,
        error,
      })),
    }),
  )
  if (!report.complete) process.exitCode = 1
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) execute()
