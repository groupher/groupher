import assert from 'node:assert/strict'
import test from 'node:test'
import { execFileSync } from 'node:child_process'
import { readFileSync, mkdtempSync, mkdirSync, writeFileSync, rmSync, realpathSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { plan, actual, argumentsFor, baselinePath, hash } from './backend-balance.mjs'
import { verifyBalance } from './backend-balance-verify.mjs'

const bytes = readFileSync(baselinePath)
const baseline = JSON.parse(bytes)
const discovery = { schema: 1, files: baseline.files.map(({ file, sha256 }) => ({ file, sha256 })) }
test('807-file plan covers baseline exactly, preserves counts and seed test roots', () => {
  const p = plan(baseline, discovery)
  assert.equal(p.mode, 'balanced')
  assert.deepEqual(
    p.assigned.map((x) => x.length),
    [101, 101, 101, 101, 101, 101, 101, 100],
  )
  assert.deepEqual(
    p.assigned.flat().sort(),
    baseline.files.map((x) => x.file),
  )
  assert.equal(p.manifest.filter((x) => x.startsWith('dev/seed/')).length, 14)
  assert(!p.manifest.some((x) => x.startsWith('test/performance/interaction_a0/')))
  assert.deepEqual(plan(baseline, structuredClone(discovery)), p)
  assert.equal(baseline.files.find((x) => x.file.endsWith('topic_inbox_joint_test.exs')).passed, 10)
  const args = argumentsFor(p, 1)
  assert(!args.includes('--partitions'))
  assert(args.includes('--max-failures'))
  assert(args.includes('TestGraph.Formatter'))
  assert.deepEqual(argumentsFor({ mode: 'native-fallback' }, 1).slice(5, 7), ['--partitions', '8'])
})
test('new, missing, shuffled, duplicated files and changed source never use balanced', () => {
  for (const change of [
    (d) => d.files.pop(),
    (d) => d.files.reverse(),
    (d) => d.files.push(d.files[0]),
    (d) => d.files.push({ file: 'test/new_test.exs', sha256: 'a'.repeat(64) }),
  ]) {
    const d = structuredClone(discovery)
    change(d)
    assert.equal(plan(baseline, d).mode, 'native-fallback')
  }
  const d = structuredClone(discovery)
  d.files[0].sha256 = 'f'.repeat(64)
  assert.equal(plan(baseline, d).reason, 'source-mismatch')
  const bad = structuredClone(baseline)
  bad.files[0].durationUs = -1
  assert.throws(() => plan(bad, discovery))
})
test('actual native statuses preserve excluded/skipped and reject duplicate identities', () => {
  const row = {
    file: 'test/a_test.exs',
    module: 'Example',
    name: 'test exact identity',
    status: 'passed',
  }
  assert.equal(actual([row, { suite: {} }]).suiteFinished, true)
  assert.equal(actual([row]).suiteFinished, false)
  assert.throws(() => actual([row, row, { suite: {} }]))
  assert.throws(() => actual([{ ...row, file: '../secret_test.exs' }, { suite: {} }]))
  assert.equal(actual([{ ...row, status: 'failed' }, { suite: {} }]).actual[0].failed, 1)
})
test('planner and independent cross-partition verifier agree, mixed mode is red', () => {
  const p = plan(baseline, discovery)
  const reports = p.assigned.map((assigned, index) => ({
    schema: 1,
    run: '1',
    attempt: '1',
    commit: 'a'.repeat(40),
    partition: index + 1,
    mode: p.mode,
    reason: p.reason,
    baselineHash: hash(bytes),
    manifest: p.manifest,
    discoveryHash: p.discoveryHash,
    planHash: p.planHash,
    assigned,
    suiteFinished: true,
    exit: 0,
    outcome: 'success',
    actual: assigned.map((file) => {
      const row = baseline.files.find((x) => x.file === file)
      return {
        ...row,
        tests: ['passed', 'skipped', 'excluded'].flatMap((status) =>
          Array.from({ length: row[status] }, (_, i) => ({
            module: 'Fixture',
            name: `${status}-${i}`,
            status,
          })),
        ),
      }
    }),
  }))
  assert.equal(verifyBalance(reports, bytes).files, 807)
  const mixed = structuredClone(reports)
  mixed[0].mode = 'native-fallback'
  mixed[0].reason = 'planning-failed'
  assert.throws(() => verifyBalance(mixed, bytes), /mixed-mode/)
})
test('real Mix discovery agrees with native formatter on three roots and actual load filter', () => {
  const dir = realpathSync(mkdtempSync(path.join(tmpdir(), 'groupher-balance-')))
  try {
    const put = (file, text) => {
      mkdirSync(path.dirname(path.join(dir, file)), { recursive: true })
      writeFileSync(path.join(dir, file), text)
    }
    put(
      'mix.exs',
      `defmodule BalanceFixture.MixProject do\n use Mix.Project\n def project, do: [app: :balance_fixture, version: "1.0.0", test_paths: ["test", "dev/seed/__test__", "dev/seed/cases/__test__"], test_load_filters: [&String.ends_with?(&1, "_test.exs")], test_ignore_filters: [~r/ignored/]]\nend\n`,
    )
    put('test/test_helper.exs', 'ExUnit.start()\n')
    put(
      'dev/seed/__test__/test_helper.exs',
      'Code.require_file("../../../test/test_helper.exs", __DIR__)\n',
    )
    put(
      'dev/seed/cases/__test__/test_helper.exs',
      'Code.require_file("../../../../test/test_helper.exs", __DIR__)\n',
    )
    for (const [index, root] of ['test', 'dev/seed/__test__', 'dev/seed/cases/__test__'].entries())
      put(
        `${root}/sample_test.exs`,
        `defmodule Example${index}Test do\n use ExUnit.Case\n test "native identity", do: assert(true)\nend\n`,
      )
    put('test/ignored.exs', '# ignored by load filter\n')
    const env = {
      ...process.env,
      MIX_ENV: 'test',
      TESTGRAPH_API: dir,
      TESTGRAPH_EVENTS: path.join(dir, 'events.jsonl'),
    }
    const out = execFileSync(
      'elixir',
      [path.resolve(import.meta.dirname, 'backend-balance-discover.exs'), dir],
      { env, encoding: 'utf8' },
    )
    const found = JSON.parse(out.split('BACKEND_BALANCE_DISCOVERY ')[1]).files.map((x) => x.file)
    execFileSync(
      'elixir',
      [
        '-r',
        path.resolve(import.meta.dirname, '../testgraph/formatter.exs'),
        '-S',
        'mix',
        'test',
        '--formatter',
        'TestGraph.Formatter',
      ],
      { cwd: dir, env, encoding: 'utf8' },
    )
    const events = readFileSync(env.TESTGRAPH_EVENTS, 'utf8').trim().split('\n').map(JSON.parse)
    assert.deepEqual([...new Set(events.filter((x) => x.name).map((x) => x.file))].sort(), found)
    assert.equal(events.filter((x) => x.status === 'passed').length, 3)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('ordinary PR native command stays separate and enabled comparison cannot hide missing reports', () => {
  const yaml = readFileSync(
    path.resolve(import.meta.dirname, '../../.github/workflows/backend-tests.yml'),
    'utf8',
  )
  assert(yaml.includes("if: steps.probe.outputs.balance != 'true'"))
  assert(yaml.includes("if: steps.probe.outputs.balance == 'true'"))
  assert(
    yaml.includes(
      'run: elixir -r ../../scripts/testgraph/formatter.exs -S mix test --partitions 8 --exclude skip_ci --max-cases 8 --max-failures 1 --formatter ExUnit.CLIFormatter --formatter TestGraph.Formatter',
    ),
  )
  assert(yaml.includes("'[backend-balance-v1]'"))
  assert(yaml.includes('test "$(git rev-parse HEAD^2)" = "$PR_HEAD"'))
  assert(yaml.includes("needs.test.outputs.probe != '' || needs.test.outputs.balance == 'true'"))
  assert(yaml.includes("if: ${{ !cancelled() && needs.test.outputs.balance == 'true' }}"))
  assert(
    yaml.includes(
      'path: ${{ runner.temp }}/backend-balance-report.json\n          if-no-files-found: error',
    ),
  )
  assert(yaml.includes('name: backend-balance-comparison-${{ github.run_attempt }}'))
  assert(!yaml.includes('needs.test.result =='))
})
