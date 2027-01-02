import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import {
  mkdtempSync,
  mkdirSync,
  writeFileSync,
  readFileSync,
  rmSync,
  symlinkSync,
  existsSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import test from 'node:test'
import { databaseInputs } from './backend-sql-template.mjs'
const planner = resolve('scripts/ci/backend-plan.mjs')
const reconcile = resolve('scripts/ci/backend-reconcile.mjs')
const phase = resolve('scripts/ci/backend-phase.mjs')
function fixture(run) {
  const root = mkdtempSync(join(tmpdir(), 'backend-ci-'))
  const write = (file, data) => {
    mkdirSync(dirname(join(root, file)), { recursive: true })
    writeFileSync(join(root, file), data)
  }
  try {
    execFileSync('git', ['init', '-q', root])
    execFileSync('git', ['-C', root, 'config', 'user.email', 'fixture@example.invalid'])
    execFileSync('git', ['-C', root, 'config', 'user.name', 'Fixture'])
    write(
      'backend/api/mix.exs',
      'test_paths: ["test", "dev/seed/__test__", "dev/seed/cases/__test__"]\ntest_load_filters: [&current_test_file?/1]\ndefp current_test_file?(file) do\n String.ends_with?(file, "_test.exs") and not String.starts_with?(file, "test/performance/interaction_a0/")\nend',
    )
    for (let i = 0; i < 12; i++) write(`backend/api/test/db_${i}_test.exs`, 'test "db", do: true')
    write('backend/api/test/cross_test.exs', 'System.cmd("pnpm", [])')
    execFileSync('git', ['-C', root, 'add', '.'])
    execFileSync('git', ['-C', root, 'commit', '-qm', 'fixture'])
    run({ root, write })
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
}
test('原生清单全量保留，历史成本只改变能力片配额与文件调度', () =>
  fixture(({ root, write }) => {
    const run = () => {
      execFileSync(process.execPath, [planner], { cwd: root })
      return JSON.parse(readFileSync(join(root, 'backend-plan.json')))
    }
    const first = run()
    assert.equal(first.files.length, 13)
    assert.equal(new Set(first.matrix.flatMap((s) => s.files)).size, 13)
    assert.equal(first.matrix.find((s) => s.files.includes('test/cross_test.exs')).javascript, true)
    write(
      '.backend-costs.json',
      JSON.stringify({ files: { 'test/cross_test.exs': { durationUs: 1e9 } } }),
    )
    const next = run()
    assert.deepEqual(next.files, first.files)
    assert.equal(next.matrix.flatMap((s) => s.files).length, 13)
    write('backend/api/test/support/git.ex', 'System.cmd("git", args)')
    assert.equal(
      run().sharedJavascript,
      false,
      'runner git does not require JavaScript dependencies',
    )
    // 共享 helper 中有动态进程调用时保守扩大 JavaScript 能力，不漏装依赖。
    write('backend/api/test/support/helper.ex', 'System.cmd("node", [])')
    execFileSync('git', ['-C', root, 'add', 'backend/api/test/support/helper.ex'])
    assert.equal(
      run().matrix.every((s) => s.javascript),
      true,
    )
  }))
test('独立核销拒绝缺失文件、重复用例和错误执行身份', () =>
  fixture(({ root, write }) => {
    execFileSync(process.execPath, [planner], { cwd: root })
    const plan = JSON.parse(readFileSync(join(root, 'backend-plan.json')))
    const seed = () => {
      for (const shard of plan.matrix) {
        const prefix = `backend-artifacts/backend-shard-${shard.partition}-1`
        write(
          `${prefix}/backend-execution.json`,
          JSON.stringify({
            planId: plan.id,
            execution: plan.execution,
            partition: shard.partition,
            files: shard.files,
            run: process.env.GITHUB_RUN_ID || 'local',
            attempt: 1,
            started: 1,
            finished: 2,
            exit: 0,
            signal: null,
          }),
        )
        write(
          `${prefix}/backend-events.jsonl`,
          [
            ...shard.files.map((file) =>
              JSON.stringify({
                file,
                module: file,
                name: 'test sample',
                status: 'passed',
                durationUs: 1,
              }),
            ),
            JSON.stringify({ suite: { run: 1 } }),
          ].join('\n'),
        )
        write(
          `${prefix}/backend-native-inventory.json`,
          JSON.stringify({ files: plan.files, helpers: plan.nativeInventory.helpers }),
        )
        write(
          `${prefix}/backend-loaded.jsonl`,
          shard.files.map((file) => JSON.stringify({ file, event: 'loaded' })).join('\n'),
        )
        write(
          `${prefix}/backend-declared.jsonl`,
          [
            ...shard.files.map((file) =>
              JSON.stringify({ file, module: file, name: 'test sample' }),
            ),
            JSON.stringify({ suite: true }),
          ].join('\n'),
        )
        write(
          `${prefix}/backend-phases.jsonl`,
          JSON.stringify({ phase: 'compile', exit: 0 }) + '\n',
        )
      }
    }
    const run = (attempt = 1) =>
      spawnSync(process.execPath, [reconcile], {
        cwd: root,
        env: { ...process.env, GITHUB_RUN_ATTEMPT: String(attempt) },
      })
    seed()
    assert.equal(run().status, 0)
    const first = plan.matrix[0]
    const events = `backend-artifacts/backend-shard-${first.partition}-1/backend-events.jsonl`
    write(events, JSON.stringify({ suite: { run: 1 } }))
    assert.notEqual(run().status, 0)
    seed()
    const content = readFileSync(join(root, events), 'utf8')
    write(events, content.split('\n')[0] + '\n' + content)
    assert.notEqual(run().status, 0)
    seed()
    const receipt = `backend-artifacts/backend-shard-${first.partition}-1/backend-execution.json`
    const data = JSON.parse(readFileSync(join(root, receipt)))
    data.execution = 'different'
    write(receipt, JSON.stringify(data))
    assert.notEqual(run().status, 0)
    seed()
    const retryRoot = `backend-artifacts/backend-shard-${first.partition}-2`
    const retry = JSON.parse(readFileSync(join(root, receipt)))
    retry.attempt = 2
    retry.exit = 2
    write(`${retryRoot}/backend-execution.json`, JSON.stringify(retry))
    write(`${retryRoot}/backend-events.jsonl`, readFileSync(join(root, events)))
    write(
      `${retryRoot}/backend-native-inventory.json`,
      JSON.stringify({ files: plan.files, helpers: plan.nativeInventory.helpers }),
    )
    write(
      `${retryRoot}/backend-loaded.jsonl`,
      first.files.map((file) => JSON.stringify({ file, event: 'loaded' })).join('\n'),
    )
    write(
      `${retryRoot}/backend-declared.jsonl`,
      readFileSync(
        join(root, `backend-artifacts/backend-shard-${first.partition}-1/backend-declared.jsonl`),
      ),
    )
    write(`${retryRoot}/backend-phases.jsonl`, JSON.stringify({ phase: 'compile', exit: 0 }) + '\n')
    assert.notEqual(run(2).status, 0, 'old success must not conceal retry failure')
    retry.exit = 0
    write(`${retryRoot}/backend-execution.json`, JSON.stringify(retry))
    assert.equal(run(2).status, 0, 'unchanged successful shards may be reused across attempts')
    retry.planId = 'different'
    write(`${retryRoot}/backend-execution.json`, JSON.stringify(retry))
    assert.notEqual(run(2).status, 0, 'a new incompatible receipt cannot fall back to old green')
  }))
test('阶段计时保留原生命令失败与退出码', () =>
  fixture(({ root }) => {
    const result = spawnSync(
      process.execPath,
      [phase, 'failure', process.execPath, '-e', 'process.exit(23)'],
      { cwd: root, env: { ...process.env, BACKEND_PHASES: join(root, 'phases.jsonl') } },
    )
    assert.equal(result.status, 23)
    const row = JSON.parse(readFileSync(join(root, 'phases.jsonl')))
    assert.equal(row.exit, 23)
    assert.ok(row.finish >= row.start)
  }))

test('SQL模板仅复用匹配的迁移输入，普通测试变化不失效，源码与配置变化拒绝复用', () =>
  fixture(({ root, write }) =>
    fixture(({ root: baseline }) => {
      symlinkSync(baseline, join(root, '.scenario-baseline'))
      const original = databaseInputs(root)
      assert.equal(original, databaseInputs(baseline))
      write('backend/api/test/db_0_test.exs', 'test "changed", do: true')
      assert.equal(databaseInputs(root), original)
      write('backend/api/lib/migration_helper.ex', 'defmodule MigrationHelper do end')
      execFileSync('git', ['-C', root, 'add', 'backend/api/lib/migration_helper.ex'])
      assert.notEqual(databaseInputs(root), original)
      write('bin/docker', '#!/bin/sh\necho "$*" >> "$MOCK_ROOT/docker-calls"\nexit 0\n')
      execFileSync('chmod', ['+x', join(root, 'bin/docker')])
      mkdirSync(join(root, '.playwright/scenarios/sql-ci'), { recursive: true })
      const script = resolve('scripts/ci/backend-sql-template.mjs')
      const clone = () =>
        execFileSync(process.execPath, [script, 'clone'], {
          cwd: root,
          env: {
            ...process.env,
            PATH: join(root, 'bin') + ':' + process.env.PATH,
            MOCK_ROOT: root,
            GITHUB_ACTIONS: 'true',
            SCENARIO_SQL_DB_PROFILE: 'postgres-docker-ci',
          },
        })
      clone()
      assert.equal(
        JSON.parse(readFileSync(join(root, '.playwright/scenarios/sql-ci/database-template.json')))
          .reused,
        false,
      )
      assert.equal(existsSync(join(root, 'docker-calls')), false)
      write('backend/api/lib/migration_helper.ex', 'defmodule MigrationHelper do end')
      // 将相同迁移 helper 纳入 baseline 后才允许克隆；两个数据库名保持不同。
      mkdirSync(join(baseline, 'backend/api/lib'), { recursive: true })
      writeFileSync(
        join(baseline, 'backend/api/lib/migration_helper.ex'),
        'defmodule MigrationHelper do end',
      )
      execFileSync('git', ['-C', baseline, 'add', 'backend/api/lib/migration_helper.ex'])
      clone()
      assert.equal(
        JSON.parse(readFileSync(join(root, '.playwright/scenarios/sql-ci/database-template.json')))
          .reused,
        true,
      )
      assert.match(
        readFileSync(join(root, 'docker-calls'), 'utf8'),
        /--template=groupher_scenario_sql_baseline groupher_scenario_sql_candidate/,
      )
    }),
  ))
