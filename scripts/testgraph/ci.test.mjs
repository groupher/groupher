import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { shadow } from './ci.mjs'

test('CI 只发布分片发现计划，不把失败、未测或原始文本变成通过证据', () => {
  const env = {
    GITHUB_SHA: 'a'.repeat(40),
    GITHUB_RUN_ID: '11',
    GITHUB_RUN_ATTEMPT: '2',
    MIX_TEST_PARTITION: '3',
    NATIVE_OUTCOME: 'failure',
  }
  const rows = [
    { file: 'test/private_test.exs', module: 'Private', name: 'test secret', status: 'passed' },
  ]
  const receipt = shadow(rows, ['backend/api/test/private_test.exs'], env)
  assert.equal(receipt.plan.source, 'ci')
  assert.equal(receipt.plan.producers[0].shard, 3)
  assert.equal(receipt.plan.producers[0].native.attempt, 2)
  assert.equal(receipt.priorityFiles, 1)
  assert.equal(receipt.feedbackOnly, true)
  assert.equal(receipt.actualCoverage, 'unknown')
  assert.equal(receipt.outcome, 'failure')
  assert.doesNotMatch(JSON.stringify(receipt), /private|secret/i)
  assert.throws(() => shadow(rows, [], { ...env, MIX_TEST_PARTITION: '9' }))
  assert.throws(() => shadow([...rows, ...rows], [], env))
})
const yaml = readFileSync(
  new URL('../../.github/workflows/backend-tests.yml', import.meta.url),
  'utf8',
)

test('只有 validate 等待预热，integration 独立准备且保留正式失败与取消', () => {
  const jobs = Object.fromEntries(
    yaml
      .split(/^  (?=\w+:\n)/m)
      .slice(1)
      .map((job) => [job.split(':', 1)[0], job]),
  )
  assert.match(jobs.validate, /^    needs: setup$/m)
  assert.doesNotMatch(jobs.integration, /^    needs:/m)
  for (const job of [jobs.validate, jobs.integration]) {
    assert.match(job, /^    if: \$\{\{ !cancelled\(\) \}\}$/m)
  }
  for (const step of ['pnpm', 'bun', 'setup_beam', 'restore_deps', 'sync_deps', 'app_key', 'app_cache', 'postgres_cache'])
    assert.ok(jobs.integration.includes(`- *${step}`), step)
  assert.match(jobs.integration, /name: Restore compiled dependencies/)
  assert.match(jobs.integration, /PREPARE_JS: 'true'/)
  assert.match(jobs.integration, /run: bash \.\.\/\.\.\/scripts\/ci\/prepare-backend.sh/)
  assert.doesNotMatch(jobs.integration, /continue-on-error:|needs\.setup/)
  assert.doesNotMatch(jobs.setup, /continue-on-error:/)
  assert.doesNotMatch(jobs.test, /^    (needs|if):/m)
  assert.match(jobs.test, /^        partition: \[1, 2, 3, 4, 5, 6, 7, 8\]$/m)
})

test('Search 切换失败仍保留成功的原生耗时，取消或采集失败时停止上传', () => {
  const [, cutover, summary, upload] = yaml.split(
    /- name: (?:Verify Search cutover on a disposable database|Summarize file timings|Upload file timings|TestGraph shadow discovery)/,
  )
  assert.match(cutover, /^        if: matrix.partition == 7$/m)
  assert.match(cutover, /^          TEST_DB_NAME: groupher_server_search_cutover_test$/m)
  assert.match(cutover, /"groupher_server_search_cutover_test" = cfg\[:database\]/)
  assert.match(cutover, /--only search_cutover --exclude skip_ci --max-cases 1 --max-failures 1/)
  assert.doesNotMatch(cutover, /continue-on-error:|--partitions/)
  assert.match(cutover, /set -o pipefail/)
  assert.match(
    summary,
    /if: \$\{\{ !cancelled\(\) && steps\.native_tests\.outcome == 'success' \}\}/,
  )
  assert.match(upload, /if: \$\{\{ !cancelled\(\) && steps\.timing\.outcome == 'success' \}\}/)
  assert.match(upload, /path: \$\{\{ runner\.temp \}\}\/backend-timing\.json/)
})

test('分片原生参数保持不变，影子步骤后置、默认关闭、错误隔离', () => {
  const [native, shadow] = yaml.split('- name: TestGraph shadow discovery')
  assert.match(
    native,
    /run: elixir -r ..\/..\/scripts\/testgraph\/formatter.exs -S mix test --partitions 8 --exclude skip_ci --max-cases 8 --max-failures 1 --formatter ExUnit.CLIFormatter --formatter TestGraph.Formatter\n/,
  )
  assert.match(native, /Verify Search cutover/)
  assert.match(shadow, /vars.TESTGRAPH_SHADOW == 'true'/)
  assert.equal(shadow.match(/continue-on-error: true/g)?.length, 2)
  assert.doesNotMatch(shadow, /devhub|dev-hub|mix test/)
})
