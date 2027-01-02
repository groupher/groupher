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

import { partitionDatabase } from './backend-inventory.mjs'
import { databaseInputs } from './backend-sql-template.mjs'
import { backendTestEvidence } from './pr-plan.mjs'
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
    write(
      'backend/api/test/cross_test.exs',
      'defmodule CrossTest do\nuse ExUnit.Case\ntest "cross", do: System.cmd("pnpm", [])\nend\n',
    )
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
      write('scripts/ci/backend-browser-snapshot-local.mjs', '// local Browser only')
      assert.equal(databaseInputs(root), original)
      const browser = databaseInputs(root, 'browser')
      assert.notEqual(browser, original)
      write('scripts/ci/backend-browser-snapshot-local.mjs', '// changed local Browser')
      assert.equal(databaseInputs(root), original)
      assert.notEqual(databaseInputs(root, 'browser'), browser)
      assert.throws(() => databaseInputs(root, 'unknown'))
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

test('动态分片库名符合原安全断言并拒绝未规划身份', () => {
  for (const partition of ['javascript-1', 'db-1', 'javascript-20']) {
    const name = partitionDatabase(partition)
    assert.match(name, /^groupher_ci_[a-z]+_[1-9]\d*_test$/)
    assert.ok(name.includes('test'))
  }
  for (const partition of ['javascript-0', '../test', 'db-1;drop', '', undefined])
    assert.throws(() => partitionDatabase(partition), /identity/)
})

test('可靠独立测试计划只执行目标，未知范围保留完整原生清单', () =>
  fixture(({ root }) => {
    const execution = execFileSync('git', ['rev-parse', 'HEAD'], {
      cwd: root,
      encoding: 'utf8',
    }).trim()
    const run = (backendFiles, executionSha = execution) => {
      execFileSync(process.execPath, [planner], {
        cwd: root,
        env: {
          ...process.env,
          CI_PLAN_JSON: JSON.stringify({
            mode: 'selected',
            execution: executionSha,
            backendFiles,
            testEvidence: {
              'backend/api/test/cross_test.exs': backendTestEvidence(
                null,
                readFileSync(join(root, 'backend/api/test/cross_test.exs'), 'utf8'),
              ),
            },
          }),
        },
      })
      return JSON.parse(readFileSync(join(root, 'backend-plan.json')))
    }
    const selected = run(['test/cross_test.exs'])
    assert.equal(selected.mode, 'selected')
    assert.deepEqual(selected.files, ['test/cross_test.exs'])
    assert.equal(selected.nativeInventory.files.length, 13)
    assert.equal(selected.matrix.length, 1)
    assert.equal(run(['full-suite']).files.length, 13)
    assert.throws(() => run(['test/not-found_test.exs']))
    assert.throws(() => run(['test/cross_test.exs'], '0'.repeat(40)))
  }))

test('编译和模板可在同一runner生产，独立入口仍校验canonical产物', () => {
  const source = readFileSync('.github/workflows/backend-prepare.yml', 'utf8')
  const compile = source
  const template = source
  assert.equal((source.match(/runs-on: ubuntu-latest/g) || []).length, 1)
  assert.match(
    source,
    /name: Produce verified compilation once\n        if: inputs.stage != 'template'/,
  )
  assert.match(source, /name: Extract same-run compilation\n        if: inputs.stage == 'template'/)
  assert.match(
    source,
    /uses: \.\/\.github\/actions\/postgres-cache\n        if: inputs.stage != 'compile'/,
  )
  const audit = compile.indexOf('Audit final canonical compilation')
  const archive = compile.indexOf('Package immutable compilation')
  assert.ok(audit >= 0 && audit < archive)
  assert.match(compile.slice(audit, archive), /CI_SHARED_COMPILED: 'true'/)
  assert.doesNotMatch(compile.slice(audit, archive), /record|continue-on-error/)
  const migration = template.indexOf('Prepare clean migration template')
  const finalAudit = template.indexOf('Audit canonical compilation after migration')
  const databaseArchive = template.indexOf('Package isolated database template')
  assert.ok(migration < finalAudit && finalAudit < databaseArchive)
  assert.match(template, /backend-database-\$\{\{ inputs.environment \}\}/)
  const backend = readFileSync('.github/workflows/backend-tests.yml', 'utf8')
  assert.match(backend, /needs: \[plan, setup_test, template_test\]/)
  assert.match(backend.split('  setup_test:')[1].split('  validate:')[0], /stage: all/)
  assert.match(backend, /inputs.shared-compiled && !inputs.shared-database/)
  assert.match(backend.split('  template_test:')[1].split('  test:')[0], /backendCapabilities, 'native'/)
  const entry = readFileSync('.github/workflows/pr-verification.yml', 'utf8')
  assert.match(
    entry.split('  prepare-test:')[1].split('  backend-dev:')[0],
    /'native'\) && 'all' \|\| 'compile'/,
  )
  assert.match(
    entry.split('  prepare-dev:')[1].split('  prepare-test:')[0],
    /outputs.browser == 'true' && 'all' \|\| 'compile'/,
  )
  assert.doesNotMatch(entry, /prepare-dev-db/)
  assert.match(
    entry.split('  backend-test:')[1].split('  backend-contracts:')[0],
    /shared-database:/,
  )
  for (const name of ['integration', 'search']) {
    const job = backend.split('\n  ' + name + ':\n')[1].split('\n  ')[0]
    assert.ok(!job.includes('template_test'))
  }
})


test('SQL 缓存只保存编译签收快照，不归档测量写入的 Mix 清单', () => {
  const workflow = readFileSync('.github/workflows/scenario-performance.yml', 'utf8')
  const prepare = workflow.indexOf('run: bash scripts/ci/prepare-sql.sh')
  const measure = workflow.indexOf('name: Prepare baseline database')
  for (const side of ['baseline', 'candidate']) {
    const restore = workflow.indexOf(`name: Restore compiled ${side} SQL application`)
    const save = workflow.indexOf(`name: Save verified ${side} SQL compilation before measurement`)
    assert.ok(restore >= 0 && restore < prepare && prepare < save && save < measure)
    assert.match(workflow.slice(restore, workflow.indexOf('      - name:', restore + 1)), /uses: actions\/cache\/restore@v6/)
    assert.match(workflow.slice(save, workflow.indexOf('      - name:', save + 1)), /uses: actions\/cache\/save@v6/)
  }
})

test('共享原生计划复用矩阵和原attempt，独立入口仍生成与核销计划', () => {
  const source = readFileSync('.github/workflows/backend-tests.yml', 'utf8')
  const block = (name) => source.split(`\n  ${name}:\n`)[1].split(/\n  [\w-]+:/)[0]
  assert.match(block('plan'), /inputs.ci-scope == 'plan' \|\| \(!inputs.shared-plan/)
  assert.match(
    block('test'),
    /inputs.shared-plan && inputs.backend-matrix \|\| needs.plan.outputs.matrix/,
  )
  for (const name of ['test', 'reconcile'])
    assert.match(
      block(name),
      /backend-plan-\$\{\{ inputs.shared-plan && inputs.backend-attempt \|\| needs.plan.outputs.attempt \}\}/,
    )
  assert.match(block('reconcile'), /SHARED_PLAN: \$\{\{ inputs.shared-plan \}\}/)
  assert.ok(block('reconcile').includes("process.env.SHARED_PLAN==='true'?'skipped':'success'"))
  assert.match(source, /matrix:\n        value: \$\{\{ jobs.plan.outputs.matrix \}\}/)
  assert.match(source, /attempt:\n        value: \$\{\{ jobs.plan.outputs.attempt \}\}/)
})
