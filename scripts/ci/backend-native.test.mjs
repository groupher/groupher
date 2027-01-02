import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, mkdirSync, readFileSync, writeFileSync, rmSync, realpathSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import test from 'node:test'

test('真实 Mix 多路径 helper、编译 tracer 和原生 formatter 同次核销动态来源及排除状态', () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'backend-native-')))
  const write = (file, value) => {
    mkdirSync(dirname(join(root, file)), { recursive: true })
    writeFileSync(join(root, file), value)
  }
  try {
    write(
      'mix.exs',
      `defmodule NativeFixture.MixProject do
      use Mix.Project
      def project, do: [app: :native_fixture, version: "0.1.0", deps: [], test_paths: ["test", "dev/seed/__test__", "dev/seed/cases/__test__"]]
    end`,
    )
    write(
      'test/test_helper.exs',
      `File.write!(System.fetch_env!("HELPER_EVENTS"), "test\\n", [:append])
      ExUnit.configure(exclude: [:later, :performance, :search_cutover], formatters: [ExUnit.CLIFormatter])
      ExUnit.start()`,
    )
    write(
      'dev/seed/__test__/test_helper.exs',
      `File.write!(System.fetch_env!("HELPER_EVENTS"), "seed\\n", [:append])
      Code.require_file("../../../test/test_helper.exs", __DIR__)`,
    )
    write(
      'dev/seed/cases/__test__/test_helper.exs',
      `File.write!(System.fetch_env!("HELPER_EVENTS"), "cases\\n", [:append])
      Code.require_file("../../../../test/test_helper.exs", __DIR__)`,
    )
    write(
      'test/external.exs',
      'defmodule ExternalFixture do\n use ExUnit.Case\n test "external", do: assert(true)\nend',
    )
    write(
      'test/one_test.exs',
      `Code.require_file("external.exs", __DIR__)
      Code.compile_string("defmodule GeneratedFixture do use ExUnit.Case; test \\\"generated\\\", do: assert(true) end", "generated.exs")
      defmodule DirectFixture do use ExUnit.Case; test "direct", do: assert(true) end`,
    )
    write(
      'dev/seed/__test__/two_test.exs',
      'defmodule ExcludedFixture do\n use ExUnit.Case\n @tag :skip_ci\n test "excluded", do: flunk("excluded")\nend',
    )
    write(
      'dev/seed/cases/__test__/three_test.exs',
      'defmodule SkippedFixture do\n use ExUnit.Case\n @tag skip: true\n test "skipped", do: flunk("skipped")\nend',
    )
    const files = [
      'test/one_test.exs',
      'dev/seed/__test__/two_test.exs',
      'dev/seed/cases/__test__/three_test.exs',
    ]
    const result = spawnSync(
      'elixir',
      [
        '-r',
        resolve('scripts/ci/backend-native-loader.exs'),
        '-r',
        resolve('scripts/ci/backend-native-formatter.exs'),
        '-r',
        resolve('scripts/testgraph/formatter.exs'),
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
        '--formatter',
        'GroupherCI.CoverageFormatter',
      ],
      {
        cwd: root,
        encoding: 'utf8',
        env: {
          ...process.env,
          MIX_ENV: 'test',
          TESTGRAPH_API: root,
          TESTGRAPH_EVENTS: join(root, 'events.jsonl'),
          BACKEND_DECLARED_EVENTS: join(root, 'declared.jsonl'),
          BACKEND_LOADED_EVENTS: join(root, 'loaded.jsonl'),
          BACKEND_REQUESTED_FILES: JSON.stringify(files),
          HELPER_EVENTS: join(root, 'helpers.txt'),
        },
      },
    )
    assert.equal(result.status, 0, result.stdout + result.stderr)
    const rows = (file) => readFileSync(join(root, file), 'utf8').trim().split('\n').map(JSON.parse)
    const events = rows('events.jsonl')
    const declarations = rows('declared.jsonl')
    assert.ok(Number.isFinite(events.at(-1).suite.run))
    assert.equal(declarations.at(-1).suite, true)
    const identity = (row) => JSON.stringify([row.file, row.module, row.name])
    assert.deepEqual(
      events.slice(0, -1).map(identity).sort(),
      declarations.slice(0, -1).map(identity).sort(),
    )
    assert.equal(events.filter((row) => row.status === 'passed').length, 3)
    assert.equal(events.filter((row) => row.status === 'skipped').length, 1)
    assert.equal(events.filter((row) => row.status === 'excluded').length, 1)
    assert.deepEqual([...new Set(rows('loaded.jsonl').map((row) => row.file))].sort(), files.sort())
    assert.deepEqual(readFileSync(join(root, 'helpers.txt'), 'utf8').trim().split('\n').sort(), [
      'cases',
      'seed',
      'test',
    ])
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})
