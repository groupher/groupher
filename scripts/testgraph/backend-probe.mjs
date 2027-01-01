import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

import { key, testPath } from './archive.mjs'
import { eventTargets as targets, select } from './backend-selection.mjs'
import { collect, runMix } from './daily.mjs'

export { select } from './backend-selection.mjs'

const api = resolve(import.meta.dirname, '../../backend/api')
const git = (...args) => execFileSync('git', args, { cwd: api, encoding: 'utf8' }).trim()
const read = (path) => JSON.parse(readFileSync(path, 'utf8'))
const write = (path, data) => writeFileSync(path, JSON.stringify(data), { flag: 'wx' })
const hash = (data) => createHash('sha256').update(data).digest('hex')
const sha = /^[0-9a-f]{40}$/
const args = ['--exclude', 'skip_ci', '--max-cases', '8', '--max-failures', '1']
const inventory = (ref = 'HEAD') =>
  git('ls-tree', '-r', '--name-only', '-z', ref, '--', 'test', 'dev/seed')
    .split('\0')
    .filter(testPath)
    .sort()

const modules = [...new Set(targets.map((target) => target.slice(0, target.lastIndexOf('.'))))]
const elapsed = (start) => Math.round(performance.now() - start)

function scope(base, head) {
  const paths = git(
    'diff',
    '--relative',
    '--no-renames',
    '--name-only',
    '-z',
    base,
    head,
    '--',
    'lib',
    'test',
    'dev/seed',
  )
    .split('\0')
    .filter(Boolean)
  return { source: paths.filter((path) => path.startsWith('lib/')), tests: paths.filter(testPath) }
}

function analyze(cwd) {
  const command = [join(import.meta.dirname, 'consumers.exs'), ...modules]
  const report = JSON.parse(
    execFileSync('elixir', command, { cwd, encoding: 'utf8', maxBuffer: 32 * 1024 * 1024 }),
  )
  return Object.values(report.results).flatMap(({ consumers }) =>
    Object.entries(consumers).flatMap(([file, paths]) =>
      paths.filter((path) => targets.includes(path.at(-1))).map((path) => ({ file, path })),
    ),
  )
}

function analyzeTree(ref, temp) {
  const archive = mkdtempSync(join(temp, 'testgraph-base-'))
  try {
    const data = execFileSync('git', ['archive', ref, 'lib', 'test', 'dev/seed'], {
      cwd: api,
      maxBuffer: 64 * 1024 * 1024,
    })
    execFileSync('tar', ['-xf', '-', '-C', archive], { input: data })
    return analyze(archive)
  } finally {
    rmSync(archive, { recursive: true, force: true })
  }
}

function plan(base, head, temp, prHead = head, eventBase = base, preview = false) {
  const started = performance.now()
  assert.match(base, sha)
  assert.match(head, sha)
  const mergeBase = git('merge-base', base, prHead)
  const changed = git('diff', '--no-renames', '--name-only', '-z', mergeBase, prHead, '--', ':/')
    .split('\0')
    .filter(Boolean)
  const { source } = scope(mergeBase, prHead)
  const wake = git(
    'log',
    '--format=%H',
    '-G',
    'wake: true',
    mergeBase + '..' + prHead,
    '--',
    'lib/groupher_server/event_hub/runner.ex',
  )
  const delegate = git(
    'log',
    '--format=%H',
    '-G',
    'defdelegate transaction',
    mergeBase + '..' + prHead,
    '--',
    'lib/groupher_server/event_hub.ex',
  )
  assert.match(wake, sha)
  assert.match(delegate, sha)
  assert.equal(git('rev-parse', delegate + '^'), wake)
  const businessBase = git('rev-parse', wake + '^')
  const business = scope(businessBase, delegate)
  const facade = 'lib/groupher_server/event_hub.ex'
  const blob = git('rev-parse', delegate + ':backend/api/' + facade)
  assert.equal(blob, git('rev-parse', prHead + ':backend/api/' + facade))
  assert(source.includes(facade) && business.source.includes(facade))
  assert(!git('show', wake + ':backend/api/' + facade).includes('defdelegate transaction('))
  assert(git('show', delegate + ':backend/api/' + facade).includes('defdelegate transaction('))
  const upstream = scope(mergeBase, base).source
  const merged = scope(base, head).source
  assert.deepEqual(merged, source)
  for (const file of source) {
    if (!upstream.includes(file)) {
      assert.equal(
        git('rev-parse', head + ':backend/api/' + file),
        git('rev-parse', prHead + ':backend/api/' + file),
      )
    }
    if (!preview)
      assert.equal(git('hash-object', file), git('rev-parse', head + ':backend/api/' + file))
  }
  const signature =
    'defdelegate transaction(callback, options), to: GroupherServer.EventHub.Publication'
  assert(!git('show', base + ':backend/api/' + facade).includes(signature))
  assert(git('show', head + ':backend/api/' + facade).includes(signature))
  const before = analyzeTree(mergeBase, temp)
  const current = preview ? analyzeTree(head, temp) : analyze(api)
  const files = inventory(head)
  const selection = select({ before, current, tests: business.tests, files })
  return {
    base,
    eventBase,
    head,
    prHead,
    mergeBase,
    changed,
    upstream,
    requiresFull: true,
    fallback: 'shared-ci-inputs-and-unproven-runtime-dependencies',
    business: {
      base: businessBase,
      wake,
      delegate,
      blob,
      ...business,
      historicalExecution: 'not-run',
      parentMissingDelegate: true,
    },
    source: source.map((file) => ({
      file,
      base: git('rev-parse', base + ':backend/api/' + file),
      pr: git('rev-parse', prHead + ':backend/api/' + file),
      head: git('rev-parse', head + ':backend/api/' + file),
    })),
    targets,
    limitations: [
      'transaction-wakeup-only',
      'broader-persist-and-inserted-consumers-unproven',
      'dynamic-dispatch-and-macros-unproven',
    ],
    ...selection,
    preparationMs: elapsed(started),
  }
}

function context() {
  const {
    GITHUB_SHA: commit,
    GITHUB_RUN_ID: run,
    GITHUB_RUN_ATTEMPT: attempt,
    RUNNER_TEMP: temp,
  } = process.env
  assert.match(commit, sha)
  assert.equal(git('rev-parse', 'HEAD'), commit)
  return { commit, run, attempt, temp }
}

function receipt(path, exit, identity) {
  const suite = {}
  const rows = collect(path, exit, false, api, suite)
  const cases = rows.map((row) => ({ file: row.file, id: hash(key(row)), status: row.status }))
  return { ...identity, ...suite, cases, exit }
}

async function execute() {
  const { commit, run, attempt, temp } = context()
  const { PR_BASE: base, PR_HEAD: head, TEST_DB_NAME: database } = process.env
  const [parent, candidate, extra] = git('show', '-s', '--format=%P', commit).split(' ')
  assert.match(parent, sha)
  assert.match(base, sha)
  assert.equal(candidate, head)
  assert.equal(extra, undefined)
  assert.equal(database, 'groupher_server_testgraph_probe')
  delete process.env.MIX_TEST_PARTITION
  const path = join(temp, 'testgraph-probe.json')
  const result = { commit, run, attempt, database, args }
  try {
    if (process.env.TESTGRAPH_PROBE_MODE === 'credentials') {
      const { businessScope } = await import('./backend-scope.mjs')
      const business = businessScope({
        base: 'e7bb79d4b9035c765e7d7bc30beafccddbff962e^',
        head: 'e7bb79d4b9035c765e7d7bc30beafccddbff962e',
        execution: commit,
        sources: [
          'lib/groupher_server/auth/credential_management.ex',
          'lib/groupher_server_web/graphql/pagi_cost.ex',
        ],
        targets: [
          'GroupherServer.Auth.CredentialManagement.page_size/1',
          'GroupherServerWeb.GraphQL.PagiCost.for_offset/1',
        ],
      })
      for (const { file, execution } of business.sources)
        assert.equal(git('hash-object', file), execution)
      const mergeBase = git('merge-base', base, head)
      result.plan = {
        ...business,
        business: { base: business.base, head: business.head, sources: business.sources },
        base: parent,
        eventBase: base,
        head: commit,
        prHead: head,
        mergeBase,
        prChanged: git('diff', '--name-only', '-z', mergeBase, head, '--', ':/')
          .split('\0')
          .filter(Boolean),
      }
    } else {
      assert.equal(process.env.TESTGRAPH_PROBE_MODE || 'eventhub', 'eventhub')
      result.plan = plan(parent, commit, temp, head, base)
    }
    const start = performance.now()
    execFileSync(
      'mix',
      [
        'run',
        '--no-start',
        '-e',
        'true = Mix.env() == :test; cfg = GroupherServer.Repo.config(); "localhost" = cfg[:hostname]; 5432 = cfg[:port]; "groupher_server_testgraph_probe" = cfg[:database]',
      ],
      { cwd: api, stdio: 'inherit' },
    )
    execFileSync('mix', ['ecto.create', '--quiet'], { cwd: api, stdio: 'inherit' })
    execFileSync('mix', ['ecto.migrate'], { cwd: api, stdio: 'inherit' })
    result.databaseMs = elapsed(start)
    const events = join(temp, 'testgraph-probe-events.jsonl')
    const started = performance.now()
    const exit = runMix({ api, args, files: result.plan.selected, path: events })
    result.executionMs = elapsed(started)
    result.exit = exit
    Object.assign(result, receipt(events, exit, {}))
    process.exitCode = exit
  } finally {
    write(path, result)
  }
}

function native() {
  const { commit, run, attempt, temp } = context()
  const partition = Number(process.env.MIX_TEST_PARTITION)
  const exit = process.env.NATIVE_OUTCOME === 'success' ? 0 : 2
  const result = receipt(process.env.TESTGRAPH_EVENTS, exit, {
    commit,
    run,
    attempt,
    partition,
    args,
    database: process.env.TEST_DB_NAME,
    executionMs: Number(process.env.NATIVE_MS),
  })
  write(join(temp, 'testgraph-native.json'), result)
}

function totals(cases) {
  const counts = { passed: 0, failed: 0, skipped: 0, excluded: 0 }
  for (const row of cases) {
    assert(Object.hasOwn(counts, row.status))
    counts[row.status]++
  }
  return { ...counts, total: cases.length }
}

/** 核销同一合成提交、同次运行中八个分片及独立选测的逐用例身份与状态。 */
export function reconcile(probe, reports, files, identity) {
  assert.equal(reports.length, 8)
  for (const report of [probe, ...reports]) {
    for (const name of ['commit', 'run', 'attempt']) assert.equal(report[name], identity[name])
    assert.deepEqual(report.args, args)
    assert(Number.isFinite(report.suiteRunUs) && report.suiteRunUs > 0)
    assert([0, 2].includes(report.exit))
    assert.equal(
      report.exit === 2,
      report.cases.some((row) => row.status === 'failed'),
    )
  }
  assert.equal(probe.database, 'groupher_server_testgraph_probe')
  assert.equal(probe.plan.head, identity.commit)
  const native = new Map()
  const partitions = new Set()
  for (const report of reports) {
    const { partition, cases } = report
    assert(
      Number.isInteger(partition) && partition >= 1 && partition <= 8 && !partitions.has(partition),
    )
    partitions.add(partition)
    assert.equal(report.database, 'groupher_server_test_' + partition)
    const observed = [...new Set(cases.map((row) => row.file))].sort()
    assert.deepEqual(
      observed,
      files.filter((_, index) => index % 8 === partition - 1),
    )
    for (const row of cases) {
      assert(!native.has(row.id))
      native.set(row.id, row)
    }
  }
  const selected = new Set(probe.plan.selected)
  assert(
    selected.size > 0 &&
      selected.size < files.length &&
      selected.size === probe.plan.selected.length,
  )
  assert.deepEqual([...new Set(probe.cases.map((row) => row.file))].sort(), [...selected].sort())
  const actual = new Map(probe.cases.map((row) => [row.id, row]))
  assert.equal(actual.size, probe.cases.length)
  const missing = [...native.values()].filter(
    (row) => selected.has(row.file) && !actual.has(row.id),
  )
  const diverged = probe.cases.filter(
    (row) => native.get(row.id)?.status !== row.status || native.get(row.id)?.file !== row.file,
  )
  const failures = [...native.values()].filter((row) => row.status === 'failed')
  const missed = failures.filter(
    (row) => !actual.has(row.id) || actual.get(row.id).status !== 'failed',
  )
  const complete =
    reports.every((report) => report.exit === 0) &&
    probe.exit === 0 &&
    !missing.length &&
    !diverged.length &&
    !missed.length
  return {
    ...identity,
    plan: probe.plan,
    complete,
    requiresFull: true,
    full: {
      files: files.length,
      tests: totals([...native.values()]),
      shards: reports.map(({ partition, suiteRunUs, executionMs }) => ({
        partition,
        suiteRunUs,
        executionMs,
      })),
    },
    selected: {
      files: selected.size,
      tests: totals(probe.cases),
      databaseMs: probe.databaseMs,
      executionMs: probe.executionMs,
      suiteRunUs: probe.suiteRunUs,
    },
    missing,
    diverged,
    missedFailures: failures.length ? missed : null,
    failureEvidence: failures.length ? 'observed' : 'no-failure-sample',
  }
}

function verify(directory) {
  const { commit, run, attempt, temp } = context()
  const identity = { commit, run, attempt }
  const probe = read(join(directory, 'testgraph-probe.json'))
  const reports = Array.from({ length: 8 }, (_, index) =>
    read(
      join(directory, 'testgraph-native-' + attempt + '-' + (index + 1), 'testgraph-native.json'),
    ),
  )
  const report = reconcile(probe, reports, inventory(), identity)
  write(join(temp, 'testgraph-comparison.json'), report)
  console.log(
    JSON.stringify({
      full: report.full,
      selected: report.selected,
      complete: report.complete,
      missedFailures: report.missedFailures,
    }),
  )
  if (!report.complete) process.exitCode = 1
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [command, base, temp, tree] = process.argv.slice(2)
  if (command === 'select') {
    const head = git('rev-parse', 'HEAD')
    console.log(JSON.stringify(plan(base, tree ?? head, temp, head, base, Boolean(tree))))
  } else if (command === 'run') await execute()
  else if (command === 'native') native()
  else if (command === 'verify') verify(base)
  else throw new Error('invalid-command')
}
