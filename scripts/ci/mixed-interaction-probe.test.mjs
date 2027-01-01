import assert from 'node:assert/strict'
import test from 'node:test'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, mkdirSync, readFileSync, writeFileSync, rmSync } from 'node:fs'
import path from 'node:path'
import { tmpdir } from 'node:os'
import { markers, testArguments } from './mixed-interaction-probe.mjs'

const root = path.resolve(import.meta.dirname, '../..')
const bootstrap = path.join(root, 'scripts/ci/mixed-interaction-bootstrap.exs')
const name =
  "test a Post and a Doc comment share current users across two cards and enforce each source's roster grant"
test('arguments preserve native full gate and original isolated timeout/seed', () => {
  const native = testArguments('native'),
    isolated = testArguments('isolated')
  assert.deepEqual(native.slice(5, 9), ['mix', 'test', '--partitions', '8'])
  assert(isolated.includes('23774'))
  assert(!isolated.includes('--partitions'))
  for (const args of [native, isolated]) {
    assert(!args.includes('--trace'))
    assert(!args.includes('--timeout'))
    assert(args.includes('--max-failures'))
  }
  assert.throws(() => testArguments('other'))
})
test('only fixed identity and safe phase counters survive; unfinished phase stays visible', () => {
  const identity = { test: name, database: 'own', system_pid: '123' }
  const text = [
    `MIXED_DIAG_VM {"system_pid":"123"}`,
    `.MIXED_DIAG_START ${JSON.stringify(identity)}`,
    `MIXED_DIAG_PHASE {"phase":"card_metrics","event":"start","query":"secret","params":["secret"]}`,
    `MIXED_DIAG_CASE ${JSON.stringify({ ...identity, sql_count: 1, query_us: 2, password: 'secret' })}`,
  ].join('\n')
  const r = markers(text, 'own')
  assert(!JSON.stringify(r).includes('secret'))
  assert.deepEqual(r.unfinishedPhases, ['card_metrics'])
  assert.equal(r.phaseBalanced, false)
  assert.throws(() => markers(text, 'other'))
  assert.throws(() => markers(text.replace('card_metrics', 'unknown_phase'), 'own'))
})
test('actual BEAM PID is stable across bootstrap and body even behind a non-exec launcher shim', () => {
  const r = spawnSync(
    '/bin/sh',
    [
      '-c',
      'elixir -r "$1" -e \'IO.puts("BEAM_END " <> System.pid())\' & wait $!',
      'mixed-shim',
      bootstrap,
    ],
    { encoding: 'utf8', env: { ...process.env, GROUPHER_MIXED_DIAG: '1' } },
  )
  assert.equal(r.status, 0, r.stderr)
  const pid = JSON.parse(r.stdout.match(/MIXED_DIAG_VM (.+)/)[1]).system_pid
  assert.equal(r.stdout.match(/BEAM_END (\d+)/)[1], pid)
  assert.notEqual(String(r.pid), pid)
  const denied = spawnSync('elixir', ['-r', bootstrap, '-e', ':ok'], {
    encoding: 'utf8',
    env: { ...process.env, GROUPHER_MIXED_DIAG: '0' },
  })
  assert.notEqual(denied.status, 0)
})
test('runner unit: native child output and exit 2 remain intact, no retry', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'groupher-mixed-runner-'))
  try {
    const bin = path.join(dir, 'bin')
    mkdirSync(bin)
    const temp = path.join(dir, 'runner')
    mkdirSync(temp)
    const helper = path.join(dir, 'child.mjs')
    writeFileSync(
      helper,
      `import fs from 'node:fs';fs.appendFileSync(process.env.INVOCATIONS,'run\\n');console.log('ORIGINAL_STDOUT');console.error('ORIGINAL_STDERR');const i={test:${JSON.stringify(name)},database:'groupher_server_test_8',system_pid:String(process.pid)};console.log('MIXED_DIAG_VM '+JSON.stringify({system_pid:String(process.pid)}));console.log('MIXED_DIAG_START '+JSON.stringify(i));for(const phase of ['publish_sources','drain','card_metrics'])for(const event of ['start','finish'])console.log('MIXED_DIAG_PHASE '+JSON.stringify({phase,event}));console.log('MIXED_DIAG_CASE '+JSON.stringify({...i,sql_count:1}));console.log('Running ExUnit with seed: 42, max_cases: 8');fs.writeFileSync(process.env.TESTGRAPH_EVENTS,JSON.stringify({file:'test/groupher_server/cms/tickets/mixed_interaction_test.exs',module:'GroupherServer.Test.CMS.Tickets.MixedInteractionTest',name:${JSON.stringify(name)},status:'failed',durationUs:1})+'\\n'+JSON.stringify({suite:{}})+'\\n');process.exit(2);`,
    )
    writeFileSync(
      path.join(bin, 'elixir'),
      `#!/bin/sh\nexec '${process.execPath}' '${helper}' "$@"\n`,
      { mode: 0o700 },
    )
    writeFileSync(
      path.join(bin, 'git'),
      `#!/bin/sh\nif [ "$1" = rev-parse ]; then printf '%s\\n' '${'a'.repeat(40)}'; elif [ "$3" = '--format=%P' ]; then printf '%s\\n' '${'c'.repeat(40)} ${'b'.repeat(40)}'; else printf '%s\\n' '[mixed-interaction-probe-v1]'; fi\n`,
      { mode: 0o700 },
    )
    const invocations = path.join(dir, 'invocations')
    const env = {
      ...process.env,
      PATH: bin + path.delimiter + process.env.PATH,
      GITHUB_ACTIONS: 'true',
      GITHUB_EVENT_NAME: 'pull_request',
      RUNNER_ENVIRONMENT: 'github-hosted',
      GITHUB_JOB: 'test',
      PR_NUMBER: '789',
      MIX_ENV: 'test',
      GITHUB_RUN_ID: '1',
      GITHUB_RUN_ATTEMPT: '1',
      GITHUB_SHA: 'a'.repeat(40),
      PR_HEAD: 'b'.repeat(40),
      MIX_TEST_PARTITION: '8',
      TEST_DB_NAME: 'groupher_server_test_8',
      RUNNER_TEMP: temp,
      TESTGRAPH_EVENTS: path.join(dir, 'events.jsonl'),
      INVOCATIONS: invocations,
    }
    const r = spawnSync(
      process.execPath,
      [path.join(root, 'scripts/ci/mixed-interaction-probe.mjs'), 'native'],
      { env, encoding: 'utf8' },
    )
    assert.equal(r.status, 2, r.stderr)
    assert(r.stdout.includes('ORIGINAL_STDOUT'))
    assert(r.stderr.includes('ORIGINAL_STDERR'))
    assert.equal(readFileSync(invocations, 'utf8'), 'run\n')
    const report = JSON.parse(readFileSync(path.join(temp, 'mixed-diag-native/result.json')))
    assert.equal(report.nativeExit, 2)
    assert.equal(report.seed, 42)
    assert.equal(report.targetEvents[0].status, 'failed')
    assert.equal(report.diagnosticComplete, true)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})
test('workflow limits new branch to tagged #789, native8 and fresh7 after formal Search', () => {
  const yaml = readFileSync(path.join(root, '.github/workflows/backend-tests.yml'), 'utf8')
  assert(yaml.includes("'[mixed-interaction-probe-v1]'"))
  assert(yaml.includes("steps.probe.outputs.mixed != 'true' || matrix.partition != 8"))
  assert(yaml.includes("steps.search_cutover.outcome == 'success'"))
  assert(yaml.includes("steps.mixed_probe.outcome != 'skipped'"))
  assert(
    yaml.includes(
      'run: elixir -r ../../scripts/testgraph/formatter.exs -S mix test --partitions 8',
    ),
  )
  assert(!yaml.includes('mixed-interaction-probe.mjs isolated\n        continue-on-error: true'))
})

test('counter helpers alone: normal mode silent; opt-in preserves values/exceptions and owner-only totals', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'groupher-mixed-counter-'))
  try {
    const script = path.join(dir, 'counter-unit.exs')
    writeFileSync(
      script,
      String.raw`
ExUnit.start()
defmodule GroupherServer.Repo do
  def config, do: [telemetry_prefix: [:unit], database: "unit_only"]
end
defmodule :telemetry do
  def attach(_, _, _, _), do: :ok
  def detach(_), do: :ok
end
Application.put_env(:groupher_server, :mixed_interaction_diagnostics, Enum.at(System.argv(), 1) == "1")
{:defmodule, _, [module, [do: {:__block__, _, forms}]]} = Code.string_to_quoted!(File.read!(hd(System.argv())))
helpers = Enum.filter(forms, fn
  {:@, _, [{:diagnostic_key, _, _}]} -> true
  {:setup, _, _} -> true
  {kind, _, [{name, _, _} | _]} when kind in [:def, :defp] and name in [:record_diagnostic_sql, :diagnostic_snapshot, :diagnostic_phase] -> true
  _ -> false
end)
body = quote do
  use ExUnit.Case, async: false
  alias GroupherServer.Repo
  unquote_splicing(helpers)
  test "a Post and a Doc comment share current users across two cards and enforce each source's roster grant" do
    counters = Process.get(@diagnostic_key)
    if counters do
      record_diagnostic_sql([], %{query_time: 100}, %{params: ["never log"]}, {make_ref(), counters})
      assert :atomics.get(counters, 1) == 0
      native = fn us -> System.convert_time_unit(us, :microsecond, :native) end
      record_diagnostic_sql([], %{query_time: native.(200), queue_time: native.(30), decode_time: native.(10)}, %{params: ["never log"]}, {self(), counters})
      assert diagnostic_snapshot(counters) == %{sql_count: 1, query_us: 200, queue_us: 30, decode_us: 10, max_query_us: 200}
    end
    for phase <- [:publish_sources, :drain, :card_metrics] do
      assert diagnostic_phase(phase, fn -> {:ok, :unchanged} end) == {:ok, :unchanged}
    end
    assert_raise RuntimeError, "original exception", fn -> diagnostic_phase(:card_metrics, fn -> raise "original exception" end) end
  end
end
Code.compile_quoted({:defmodule, [], [module, [do: body]]}, "counter-unit-only.exs")
`,
    )
    const source = path.join(
      root,
      'backend/api/test/groupher_server/cms/tickets/mixed_interaction_test.exs',
    )
    for (const enabled of ['0', '1']) {
      const r = spawnSync('elixir', [script, source, enabled], { encoding: 'utf8' })
      assert.equal(r.status, 0, r.stderr)
      assert(!r.stdout.includes('never log'))
      if (enabled === '0') assert(!r.stdout.includes('MIXED_DIAG_'))
      else {
        const result = markers(r.stdout, 'unit_only')
        assert.equal(result.cases.length, 1)
        assert.equal(result.cases[0].sql_count, 1)
        assert.equal(result.cases[0].query_us, 200)
        assert.equal(result.phaseBalanced, true)
      }
    }
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})
