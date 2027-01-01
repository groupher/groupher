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
test('分片原生参数保持不变，影子步骤后置、默认关闭、错误隔离', () => {
  const yaml = readFileSync(
    new URL('../../.github/workflows/backend-tests.yml', import.meta.url),
    'utf8',
  )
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
