import { tempDir } from '../verification/test-fixtures.mjs'
import { execFileSync, spawnSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { join } from 'node:path'
import { mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { digest } from '../verification/plan.mjs'
import { monitor } from '../verification/monitor.mjs'
import { openStore } from '../verification/store.mjs'
import { inspectWorkspace } from '../verification/workspace.mjs'
import { planFull } from '../verification/testgraph.mjs'
import { domainModules } from './domains.mjs'
import { daily } from './daily.mjs'
import { pack, unpack, refresh, priorities, scan } from './archive.mjs'

const version = digest('tool')
const workspace = {
  workspaceId: 'fixture',
  baseCommit: 'a'.repeat(40),
  candidateCommit: 'b'.repeat(40),
  workspaceDigest: digest('input'),
}
const a = 'test/a_test.exs'
const b = 'test/b_test.exs'
const row = (file) => ({ file, module: 'Example', name: 'test read', status: 'passed' })
const rows = [row(a), row(b)]
const changed = ['backend/api/lib/a.ex', 'backend/api/' + a]
function fixture(t) {
  const root = tempDir(t, 'graph-')
  const api = join(root, 'backend/api')
  for (const path of ['lib', 'dev', 'test', 'config', 'priv', 'scripts'])
    mkdirSync(join(api, path), { recursive: true })
  for (const path of [a, b, 'mix.exs', 'mix.lock', '.tool-versions'])
    writeFileSync(join(api, path), path)
  return {
    root,
    api,
    dir: join(root, 'output'),
    args: [],
    workspace,
    changed,
    full: true,
    checkpoint: () => true,
  }
}
test('完整建档、热复用、局部更新、版本和污染失效', (t) => {
  const { api } = fixture(t)
  const cold = refresh(scan(api), version, unpack('', version), () => rows)
  assert.equal(cold.mode, 'cold')
  const raw = pack(cold.data)
  const old = unpack(raw, version)
  assert.equal(refresh(scan(api), version, old, () => assert.fail()).mode, 'hot')
  writeFileSync(join(api, a), 'different')
  const local = refresh(scan(api), version, old, (files) => {
    assert.deepEqual(files, [a])
    return [{ ...row(a), name: 'test updated' }]
  })
  assert.equal(local.refreshed, 1)
  assert.deepEqual(local.data.rows, [row(b), { ...row(a), name: 'test updated' }])
  assert.equal(unpack(raw, digest('other')).reason, 'version')
  assert.equal(unpack(raw.replace('Example', 'Damaged'), version).reason, 'polluted')
  rmSync(join(api, a))
  assert.equal(
    refresh(scan(api), version, old, (files) => {
      assert.deepEqual(files, [])
      return [row(b)]
    }).mode,
    'rebuild',
  )
})
test('上次失败与文件变更重叠时只调度一次，保留全部原因', (t) => {
  const { api } = fixture(t)
  const snapshot = scan(api)
  const prior = [
    { ...row(a), hash: snapshot.files[a] },
    { ...row(b), hash: 'stale' },
  ]
  const priority = priorities(snapshot, rows, prior, changed)
  assert.deepEqual(priority, [
    { file: a, reasons: ['previous-failure', 'changed-test', 'source-test'] },
  ])
  const input = { workspace, version, head: snapshot.head, rows, files: snapshot.tests, priority }
  const { plan, batches } = planFull(input)
  assert.deepEqual(batches, [[a], [b]])
  assert.equal(plan.scope, 'full')
  assert.equal(plan.producers[0].items.length, 2)
  assert.throws(() => planFull({ ...input, priority: priority.concat(priority) }))
  assert.throws(() => planFull({ ...input, priority: [{ file: 'unknown' }] }))
})
function runner(calls, fail = false) {
  return ({ path, files, dry, stale }) => {
    calls.push(dry ? 'discover' : stale ? 'stale' : files)
    const events = rows
      .filter((row) => !files.length || files.includes(row.file))
      .map((row) => (!dry && fail && row.file === a ? { ...row, status: 'failed' } : row))
    writeFileSync(
      path,
      [...events, { suite: { run: 100 } }].map((e) => JSON.stringify(e)).join('\n'),
    )
    return events.some((e) => e.status === 'failed') ? 2 : 0
  }
}
test('优先批失败继续执行，失败不发布发现缓存，后续成功才建档', async (t) => {
  const context = fixture(t)
  const calls = []
  const failed = await daily({ ...context, run: runner(calls, true) })
  assert.deepEqual(calls, ['discover', []])
  assert.equal(failed.schedule, 'merged')
  assert.equal(failed.exit, 2)
  const repeated = []
  const again = await daily({ ...context, changed: [], run: runner(repeated, true) })
  assert.deepEqual(repeated, ['discover', [a], [b]])
  assert.equal(again.exit, 2)
  assert.equal(again.failures.length, 1)
  assert.equal(again.reconciled, 2)
  assert.equal(failed.reconciled, 2)
  assert.throws(() => readFileSync(join(context.dir, 'discovery.json')), /ENOENT/)
  const split = []
  const success = await daily({ ...context, changed: [], run: runner(split) })
  assert.deepEqual(split, ['discover', [a], [b]])
  assert.ok(success.bind)
  assert.equal(success.publication, undefined)
  assert.equal(success.exit, 0)
  assert.equal(success.priority[0].reasons[0], 'previous-failure')
  const hot = []
  await daily({ ...context, changed: [], run: runner(hot) })
  assert.deepEqual(hot, [[]])
})
test('原生 stale 不强制建档，发现异常回退原生全量，输入漂移不能发布', async (t) => {
  const context = fixture(t)
  const calls = []
  await daily({ ...context, full: false, run: runner(calls) })
  assert.deepEqual(calls, ['stale'])
  const fallback = await daily({
    ...context,
    run: (req) => {
      if (req.dry) throw new Error('discovery')
      return runner(calls)(req)
    },
  })
  assert.deepEqual(calls, ['stale', []])
  assert.match(fallback.issues[0], /native-fallback/)
  const drift = await daily({ ...context, checkpoint: () => false, run: runner([]) })
  assert.notEqual(drift.exit, 0)
  assert.throws(() => readFileSync(join(context.dir, 'discovery.json')), /ENOENT/)
})

test('历史失败独立先跑，变更相关批与其余文件不重复', (t) => {
  const { api } = fixture(t)
  const c = 'test/c_test.exs'
  writeFileSync(join(api, c), 'new')
  const snapshot = scan(api)
  const priority = [
    { file: b, reasons: ['changed-test'] },
    { file: a, reasons: ['previous-failure', 'changed-test'] },
  ]
  const result = planFull({
    workspace,
    version,
    head: snapshot.head,
    rows: [...rows, row(c)],
    files: snapshot.tests,
    priority,
  })
  assert.deepEqual(result.batches, [[a], [b], [c]])
  assert.deepEqual(
    result.decision.first.map((item) => item.file),
    [a],
  )
})

test('采集只关联直接命中，局部更新保留未改动关系，污染计数拒绝', async (t) => {
  const { relations, relevant } = await import('./relations.mjs')
  const { api } = fixture(t)
  const mod = 'GroupherServerWeb.Resolvers.Widgets'
  const mfa = mod + '.settings/3'
  const call = {
    module: mod,
    function: 'settings',
    arity: 3,
    count: 1,
    phase: 'test',
    kind: 'direct',
  }
  const report = {
    targets: [
      mod,
      'GroupherServerWeb.Resolvers.Credentials',
      'GroupherServerWeb.Resolvers.AlertWall',
    ],
    result: { total: 2, failures: 0, excluded: 0, skipped: 0 },
    installed: [mfa],
    counters: { [mfa]: 2 },
    call_count: 2,
    dropped: 0,
    unattributed: 0,
    unknown: [],
    ambiguous: 1,
    ambiguous_calls: [{ ...call, kind: 'service' }],
    tests: [
      { ...row(a), calls: [call] },
      { ...row(b), calls: [] },
    ],
    unexecuted: [],
  }
  const other = domainModules.messaging[0]
  const joint = {
    ...report,
    targets: [...report.targets, ...Object.values(domainModules).flat()],
    installed: [mfa, other + '.settings/3'],
    counters: { [mfa]: 2, [other + '.settings/3']: 1 },
    call_count: 3,
    unattributed: 1,
    unknown: [{ ...call, module: other, kind: 'unknown' }],
  }
  const readJoint = (data) => relations(data, rows, api, true, true)
  assert.deepEqual([...readJoint(joint).values()], [[mfa], []])
  assert.throws(() => readJoint({ ...joint, unattributed: 0 }))
  assert.throws(() =>
    readJoint({ ...joint, unknown: [{ ...call, kind: 'unknown' }], counters: { [mfa]: 3 } }),
  )
  const hints = relations(report, rows)
  assert.deepEqual([...hints.values()], [[mfa], []])
  const { data } = refresh(scan(api), version, {}, () => rows)
  data.rows[0].calls = [mfa]
  writeFileSync(join(api, b), 'edit')
  const next = refresh(scan(api), version, { data }, () => [row(b)])
  const changed = ['backend/api/lib/groupher_server_web/resolvers/widgets.ex']
  assert.deepEqual(
    relevant(rows, changed, scan(api), next.data).map((r) => r.file),
    [a],
  )
  assert.throws(() => relations({ ...report, dropped: 1 }, rows))
  assert.throws(() => relations({ ...report, call_count: 0 }, rows))
  assert.throws(() => relations({ ...report, tests: [] }, rows))
})

test('发现清单与实际身份或状态不符时拒绝复用，保留额外失败', async (t) => {
  for (const patch of [{ name: 'test different', status: 'failed' }, { status: 'skipped' }]) {
    const context = fixture(t)
    const result = await daily({
      ...context,
      run: (req) => {
        const code = runner([])(req)
        if (req.dry) return code
        writeFileSync(
          req.path,
          [{ ...row(a), ...patch }, row(b), { suite: { run: 2 } }]
            .map((x) => JSON.stringify(x))
            .join('\n'),
        )
        return patch.status === 'failed' ? 2 : 0
      },
    })
    assert.notEqual(result.exit, 0)
    assert.equal(result.failures.length, patch.status === 'failed' ? 1 : 0)
    assert.match(result.issues.join(','), /identity-drift|status-drift/)
    assert.throws(() => readFileSync(join(context.dir, 'discovery.json')), /ENOENT/)
  }
})

function receipts(root) {
  return openStore(join(root, '.playwright/verification'), { readOnly: true })
}

test('历史基线发布已提交的变更，并独立保留候选提交和工作区身份', async (t) => {
  const { root } = fixture(t)
  const env = {
    ...process.env,
    GIT_CONFIG_GLOBAL: '/dev/null',
    GIT_CONFIG_NOSYSTEM: '1',
    TESTGRAPH_DEV_COST: '0',
    PATH: root + ':' + process.env.PATH,
  }
  const git = (...args) => execFileSync('git', args, { cwd: root, env })
  const commit = () => {
    git('add', '.')
    git('-c', 'user.name=Test', '-c', 'user.email=test@example.org', 'commit', '-qm', 'fixture')
  }
  git('init', '-q')
  writeFileSync(join(root, '.gitignore'), '.playwright/\n')
  writeFileSync(join(root, 'mix'), '#!/bin/sh\nexit 99\n', { mode: 0o755 })
  const events = [...rows, { suite: { run: 2 } }].map((r) => JSON.stringify(r)).join('\n')
  writeFileSync(
    join(root, 'elixir'),
    `#!/bin/sh\n[ "$1" = "--version" ] && exit 0\nprintf '%s\\n' '${events}' > "$TESTGRAPH_EVENTS"\n`,
    { mode: 0o755 },
  )
  commit()
  writeFileSync(join(root, changed[0]), 'change')
  commit()
  const expected = inspectWorkspace(root, 'HEAD~1')
  const script = `import { runDaily } from '${new URL('./daily.mjs', import.meta.url)}'
    process.exitCode = await runDaily([], true, ['${changed[0]}'], '${expected.baseCommit}')`
  execFileSync(process.execPath, ['--input-type=module', '-e', script], { cwd: root, env })
  const store = receipts(root)
  const { plan } = store.inspect(store.ids()[0])
  assert.equal(expected.changes.length, 1)
  assert.equal(plan.baseCommit, expected.baseCommit)
  assert.equal(plan.candidateCommit, expected.candidateCommit)
  assert.equal(plan.workspaceDigest, expected.workspaceDigest)
  assert.deepEqual(plan.changes, expected.changes)

  git('pack-refs', '--all')
  const refs = await monitor(root, join(root, '.playwright/testgraph'), expected.baseCommit)
  try {
    git('branch', 'other', 'HEAD~1')
    git('pack-refs', '--all')
    assert.equal((await refs.checkpoint()).changed, false)
    const branch = git('symbolic-ref', 'HEAD').toString().trim()
    git('update-ref', branch, expected.baseCommit)
    git('update-ref', branch, expected.candidateCommit)
    assert.equal((await refs.checkpoint()).changed, true)
  } finally {
    await refs.close()
  }
  const watcher = await monitor(root, join(root, '.playwright/testgraph'), expected.baseCommit)
  try {
    assert.deepEqual((await watcher.checkpoint()).version, expected)
    writeFileSync(join(root, changed[0]), 'later edit')
    const check = await watcher.checkpoint()
    assert.equal(check.changed, true)
    assert.equal(check.version.baseCommit, expected.baseCommit)
    assert.notEqual(check.version.workspaceDigest, expected.workspaceDigest)
    assert.equal(check.version.changes[0].committed, true)
    assert.equal(check.version.changes[0].working, true)
  } finally {
    await watcher.close()
  }
})

test('另一轮先发布时不覆盖较新证据', async (t) => {
  const context = fixture(t)
  const path = join(context.dir, 'failures.json')
  const result = await daily({
    ...context,
    run: (req) => {
      if (!req.dry) writeFileSync(path, 'new-generation')
      return runner([])(req)
    },
  })
  assert.ok(result.issues.includes('concurrent-update'))
  assert.equal(readFileSync(path, 'utf8'), 'new-generation')
  assert.equal(result.exit, 1)
  const { evidence, snapshot } = receipts(context.root).read(result.bind)
  assert.equal(evidence.reports[0].exitCode, 0)
  assert.equal(evidence.reports[0].reason, 'concurrent-update')
  assert.equal(snapshot.drift, false)
  assert.equal(snapshot.counts.accepted, 0)
  assert.equal(snapshot.verdict, 'incomplete')
  assert.deepEqual(snapshot.failures, [])
})

test('缓存锁不可用时拒签，只有真实的原生失败才报告 runner-exit', async (t) => {
  for (const fail of [false, true]) {
    const context = fixture(t)
    mkdirSync(join(context.dir, 'publish.lock'), { recursive: true })
    const calls = []
    const result = await daily({ ...context, run: runner(calls, fail) })
    assert.deepEqual(calls, ['discover', []])
    assert.equal(result.exit, fail ? 2 : 1)
    const { evidence, snapshot } = receipts(context.root).read(result.bind)
    assert.equal(evidence.reports[0].exitCode, fail ? 2 : 0)
    assert.equal(evidence.reports[0].reason, 'cache-unavailable')
    assert.equal(snapshot.counts.accepted, 0)
    assert.equal(snapshot.verdict, fail ? 'failed' : 'incomplete')
    assert.equal(
      snapshot.failures.some((f) => f.code === 'runner-exit'),
      fail,
    )
    assert.equal(
      snapshot.failures.some((f) => f.code === 'execution'),
      fail,
    )
  }
})

test('按冻结根归一绝对路径，拒绝越界与同身份重复', async (t) => {
  const { api, root } = fixture(t)
  const { collect } = await import('./daily.mjs')
  const output = join(root, 'suite.jsonl')
  const record = (items) =>
    writeFileSync(
      output,
      [...items, { suite: { run: 1 } }].map((x) => JSON.stringify(x)).join('\n'),
    )
  record([row(join(api, a))])
  assert.deepEqual(collect(output, 0, false, api), [row(a)])
  record([row(join(api, a)), row(a)])
  assert.throws(() => collect(output, 0, false, api), /invalid-identity/)
  record([row(join(root, a))])
  assert.throws(() => collect(output, 0, false, api), /outside-api/)
})

test('共享收据目录不可用时原生只执行一次，保留失败退出码', async (t) => {
  const context = fixture(t)
  writeFileSync(join(context.root, '.playwright'), 'blocked')
  const calls = []
  const result = await daily({ ...context, run: runner(calls, true) })
  assert.equal(result.publication, 'unavailable')
  assert.deepEqual(calls, ['discover', []])
  assert.equal(result.exit, 2)
})

test('原生布尔断言识别常量方向，模糊值与异常文本不采集', (t) => {
  const { root } = fixture(t)
  const path = join(root, 'assert.jsonl')
  const formatter = fileURLToPath(new URL('./formatter.exs', import.meta.url))
  const sample = `
 ExUnit.start(formatters: [TestGraph.Formatter])
 defmodule DiagnosticTest do
   use ExUnit.Case
   defp value(), do: false
   test "left", do: assert(true == value())
   test "right", do: assert(value() == true)
   test "unknown", do: assert(value() == (not value()))
   test "private", do: flunk("private-data")
 end
 `
  const result = spawnSync('elixir', ['-r', formatter, '-e', sample], {
    env: { ...process.env, TESTGRAPH_EVENTS: path, TESTGRAPH_API: root },
  })
  assert.equal(result.status, 2)
  const text = readFileSync(path, 'utf8')
  assert.doesNotMatch(text, /private-data/)
  const rows = text
    .trim()
    .split('\n')
    .map((line) => JSON.parse(line))
    .filter((row) => row.status)
  assert.equal(rows.length, 4)
  for (const row of rows)
    assert.deepEqual(
      row.assertion,
      /left|right/.test(row.name) ? { actual: false, expected: true } : null,
    )
})

function auditFixture(t, auditDomains = true) {
  const ctx = fixture(t)
  const source = join(ctx.api, 'lib/groupher_server/monitor/findings')
  mkdirSync(source, { recursive: true })
  writeFileSync(join(source, 'api_query.ex'), 'fixture')
  return { ...ctx, measureCost: auditDomains, auditDomains }
}

function prediction(domains = {}) {
  return ({ id, version, snapshot }) => ({
    runId: id,
    head: snapshot.head,
    version,
    workspace,
    files: [a],
    requiredFiles: [a],
    directFiles: [a],
    unknown: [],
    domains,
    reasons: {},
    feedbackOnly: true,
    requiresFull: true,
    scanMs: 1,
  })
}

test('Monitor 仅跟随全量实际批次，审计缺失不重试、不改变原生结论', async (t) => {
  const context = auditFixture(t, false)
  const calls = []
  const tracked = []
  const run = (req) => {
    tracked.push(!!req.audit)
    return runner(calls)(req)
  }
  const fullResult = await daily({ ...context, run, auditMonitor: true })
  assert.equal(fullResult.exit, 0)
  assert.equal(fullResult.reconciled, 2)
  assert.equal(fullResult.monitorAudit.complete, false)
  assert.deepEqual(tracked, [false, true])
  assert.deepEqual(calls, ['discover', []])
  const failed = await daily({ ...context, run: runner([], true), auditMonitor: true })
  assert.equal(failed.exit, 2)
  tracked.length = 0
  calls.length = 0
  const split = await daily({ ...context, run, auditMonitor: true })
  assert.equal(split.exit, 0)
  assert.deepEqual(tracked, [true, true])
  assert.deepEqual(calls, [[a], [b]])
  tracked.length = 0
  const stale = await daily({ ...context, run, full: false, auditMonitor: true })
  assert.equal(stale.monitorAudit, undefined)
  assert.deepEqual(tracked, [false])
  tracked.length = 0
  const off = await daily({ ...context, run, auditMonitor: false })
  assert.equal(off.monitorAudit, undefined)
  assert.equal(tracked.some(Boolean), false)
})

test('成本采集只观察原生执行，失败保留身份，合同缺失和输入漂移可见', async (t) => {
  const ctx = { ...fixture(t), full: false, measureCost: true }
  const calls = []
  const receipt = (s) => JSON.parse(readFileSync(join(ctx.dir, s.id, 'dev-cost.json'), 'utf8'))
  const one = await daily({ ...ctx, run: runner(calls, true) })
  assert.equal(one.exit, 2)
  const first = receipt(one)
  assert.equal(first.native.counts.failed, 1)
  assert.equal(first.timings.suiteRunMs, 0.1)
  assert.equal(first.savingsMs, null)
  writeFileSync(join(ctx.dir, 'shadow.json'), '{')
  let publications = 0
  ctx.predict = ({ id, deferPublish }) => {
    deferPublish(() => {
      publications++
      return { current: 'written' }
    })
    return {
      ...first.binding,
      runId: id,
      files: [a],
      requiredFiles: [a, b],
      unknown: [],
      directFiles: [a],
      feedbackOnly: true,
      requiresFull: true,
    }
  }
  const two = receipt(await daily({ ...ctx, run: runner(calls) }))
  assert.deepEqual(two.contract.missingRequiredInCandidate, [b])
  assert.deepEqual(two.contract.nativeOutsideCandidate, [b])
  const drift = receipt(await daily({ ...ctx, checkpoint: () => false, run: runner(calls) }))
  assert.equal(drift.native.complete, false)
  assert.equal(publications, 1)
  ctx.predict = () => {
    throw new Error('broken scanner')
  }
  const invalid = await daily({ ...ctx, run: runner(calls, true) })
  assert.equal(invalid.exit, 2)
  assert.equal(receipt(invalid).contract.available, false)
  const off = await daily({ ...ctx, measureCost: false, run: runner(calls) })
  assert.equal(off.cost, undefined)
  assert.deepEqual(calls, Array(5).fill('stale'))
})

test('正常全量发现前冻结，每个实际批次只执行一次，拒绝事后改写或丢失的预测', async (t) => {
  const ctx = auditFixture(t)
  const calls = []
  const predict = prediction()
  const run = (req) => {
    const path = join(req.path, '..', 'shadow.json')
    const frozen = JSON.parse(readFileSync(path, 'utf8'))
    if (req.dry) assert.equal(req.audit, undefined)
    else {
      assert.equal(req.audit.allDomains, true)
      assert.deepEqual(frozen.files, [a])
      writeFileSync(path, JSON.stringify({ ...frozen, files: [a, b] }))
    }
    return runner(calls)(req)
  }
  const result = await daily({ ...ctx, predict, run })
  assert.deepEqual(calls, ['discover', []])
  assert.equal(result.exit, 0)
  assert.equal(result.reconciled, 2)
  assert.equal(result.cost.shadow, false)
  assert.equal(result.shadow.issue, 'prediction-missing-or-drifted')
  assert.equal(result.shadow.complete, false)
  const off = await daily({
    ...ctx,
    auditDomains: false,
    predict,
    run: (req) => {
      assert.equal(req.audit, undefined)
      return runner(calls)(req)
    },
  })
  assert.equal(off.cost.shadow, true)
  assert.equal(off.shadow.complete, false)
  assert.equal(off.exit, 0)
  const report = JSON.parse(readFileSync(join(ctx.dir, off.id, 'shadow-review.json')))
  assert.equal(report.requiresFull, true)
  assert.equal(report.savingsMs, null)
})

test('三域随同一原生批次核对，冻结预测之外的真实身份触发漏选报警', async (t) => {
  const ctx = auditFixture(t)
  const tool = spawnSync('elixir', ['--version'], { encoding: 'utf8' }).stdout
  const targets = [
    'GroupherServer.Monitor.Findings.ApiQuery',
    'GroupherServer.Messaging.DeliveryWindow',
    'GroupherServer.Messaging.DeliverySchedule',
    'GroupherServer.Messaging.DeliveryAttempt',
    'GroupherServer.CMS.Interactions.Projection.Query',
    'GroupherServer.CMS.Interactions.Projection.AsyncRead',
    'GroupherServer.CMS.Interactions.DefaultViewerState',
  ]
  const installed = [
    ...targets.map((m) => m + '.read/1'),
    ...['detect/3', 'evidence/3', 'candidate/4', 'evidence_record/2'].map(
      (f) => targets[0] + '.' + f,
    ),
  ]
  const calls = []
  const predict = prediction(
    Object.fromEntries(
      ['monitor', 'messaging', 'interactions'].map((d) => [d, { files: [a], rawFiles: [a] }]),
    ),
  )
  const run = (req) => {
    if (!req.dry) {
      assert.equal(req.audit.allDomains, true)
      const methods = [targets[0], targets[1], targets.at(-1)]
      const report = {
        targets,
        installed,
        elixir: tool.match(/Elixir (\S+)/)[1],
        otp: tool.match(/Erlang\/OTP (\d+)/)[1],
        result: { total: 2, failures: 0, excluded: 0, skipped: 0 },
        unexecuted: [],
        tests: rows.map((row, i) => ({
          ...row,
          calls: methods.slice(i ? 2 : 0, i ? 3 : 2).map((module) => ({
            module,
            function: 'read',
            arity: 1,
            kind: 'direct',
            phase: 'test',
            count: 1,
          })),
        })),
        ambiguous_calls: [],
        ambiguous: 0,
        unknown: [],
        dropped: 0,
        unattributed: 0,
        call_count: 3,
        counters: Object.fromEntries(methods.map((m) => [m + '.read/1', 1])),
      }
      writeFileSync(
        req.audit.path,
        JSON.stringify({ binding: req.audit.binding, setupUs: 10, finalizeUs: 20, report }),
      )
    }
    return runner(calls)(req)
  }
  const result = await daily({ ...ctx, predict, run })
  assert.deepEqual(calls, ['discover', []])
  assert.equal(result.exit, 0)
  assert.equal(result.monitorAudit.complete, true)
  const review = JSON.parse(readFileSync(join(ctx.dir, result.id, 'shadow-review.json')))
  assert.deepEqual(review.issues, ['missed-dynamic:interactions'])
  assert.deepEqual(review.domains.interactions.missedFiles, [b])
  assert.deepEqual(review.domains.monitor.hitFiles, [a])
  assert.deepEqual(review.domains.messaging.hitFiles, [a])
  assert.equal(review.complete, false)
  assert.equal(review.requiresFull, true)
})

test('全量后批中断时已经通知前批失败', async (t) => {
  const context = fixture(t)
  await daily({ ...context, run: runner([], true) })
  const progress = []
  await assert.rejects(
    daily({
      ...context,
      changed: [],
      onProgress: (partial) => progress.push(partial),
      run: (request) => {
        if (request.files.includes(b)) throw new Error('interrupted')
        return runner([], true)(request)
      },
    }),
    /interrupted/,
  )
  assert.deepEqual(
    progress.map((step) => step.failures),
    [[a]],
  )
})

test('嵌套分支的直接引用目录缺失时不声称完整监测', async (t) => {
  const { root, dir } = fixture(t)
  const git = (...args) =>
    execFileSync('git', args, {
      cwd: root,
      env: { ...process.env, GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_NOSYSTEM: '1' },
    })
  git('init', '-q', '-b', 'topic/nested')
  git('config', 'core.logAllRefUpdates', 'false')
  git('add', '.')
  git('-c', 'user.name=Test', '-c', 'user.email=test@example.org', 'commit', '-qm', 'sample')
  git('pack-refs', '--all')
  mkdirSync(dir, { recursive: true })
  const watcher = await monitor(root, dir)
  try {
    assert.equal((await watcher.checkpoint()).coverage, 'sampled')
  } finally {
    await watcher.close()
  }
})
