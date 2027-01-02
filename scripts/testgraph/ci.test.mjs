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

test('轻量计划只阻塞原生矩阵，独立能力和validate不再等待重型预热', () => {
  const jobs = Object.fromEntries(
    yaml
      .split(/^  (?=\w+:\n)/m)
      .slice(1)
      .map((job) => [job.split(':', 1)[0], job]),
  )
  assert.doesNotMatch(jobs.validate, /^    needs:/m)
  assert.doesNotMatch(jobs.integration, /^    needs:/m)
  assert.match(jobs.test, /^    needs: plan$/m)
  assert.match(jobs.test, /fromJSON\(needs.plan.outputs.matrix\)/)
  assert.doesNotMatch(jobs.plan, /pnpm install|mix compile|postgres-cache/)
  assert.match(jobs.integration, /PREPARE_JS: 'true'/)
  assert.doesNotMatch(jobs.integration, /continue-on-error:|needs\.setup/)
  assert.match(jobs.reconcile, /needs: \[plan, test, validate, integration, contracts, search\]/)
})

test('Search 使用独立数据库，原生失败仍上传用例与阶段证据', () => {
  const search = yaml.split('\n  search:')[1].split('\n  reconcile:')[0]
  assert.match(search, /TEST_DB_NAME: groupher_server_search_cutover_test/)
  assert.match(search, /--only search_cutover --exclude skip_ci --max-cases 1 --max-failures 1/)
  assert.doesNotMatch(search, /continue-on-error:|--partitions/)
  assert.match(search, /set -o pipefail/)
  const upload = yaml
    .split('name: Upload native cases, timings and execution receipt')[1]
    .split('  contracts:')[0]
  assert.match(upload, /if: always\(\)/)
  for (const file of ['backend-execution.json', 'backend-events.jsonl', 'backend-phases.jsonl'])
    assert.ok(upload.includes(file))
})

test('原生安全参数保留，JS仅能力片安装，取消和失败不能空绿', () => {
  const runner = readFileSync(new URL('../ci/backend-execute.mjs', import.meta.url), 'utf8')
  const compactRunner = runner.replace(/\s+/g, ' ')
  for (const flag of [
    "'--exclude', 'skip_ci'",
    "'--max-cases', '8'",
    "'--max-failures', '1'",
    "'TestGraph.Formatter'",
  ])
    assert.ok(compactRunner.includes(flag))
  assert.doesNotMatch(runner, /--partitions|--timeout/)
  assert.match(yaml, /if: matrix.javascript/)
  assert.match(yaml, /Require every backend capability/)
  assert.match(yaml, /Reconcile planned files with actual ExUnit identities/)
  assert.doesNotMatch(
    yaml,
    /TestGraph shadow discovery|testgraph-eventhub|testgraph-credentials-v1/,
  )
})
