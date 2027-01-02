import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import test from 'node:test'
import { runtimeForFiles, productionInputsChanged } from '../../frontend/e2e/ci/runtime-plan.mjs'
import { layout } from '../../frontend/e2e/ci/browser-shards.mjs'

const source = 'community/about.live.spec.ts'
const proof = 'reviewed source'
const entries = [
  {
    id: 'community.about',
    checks: {
      e2e: {
        tests: ['community.about.read'],
        runtime: {
          closed: true,
          source,
          services: ['community'],
          data: ['home'],
          proof: {
            ['frontend/e2e/scenarios/' + source]: createHash('sha256').update(proof).digest('hex'),
          },
        },
      },
    },
  },
]
const options = { productionChanged: false, read: () => proof }
test('已声明来源不变的Community场景传递闭包包含Auth/API与home，不启动Workspace', () => {
  assert.deepEqual(runtimeForFiles([source], entries, options), {
    mode: 'closed',
    reason: 'declared-and-source-bound',
    services: ['phoenix', 'auth', 'community'],
    data: ['home'],
  })
})
test('未知、共享来源歧义、来源漂移、生产变化和缺声明均全栈回退', () => {
  for (const runtime of [
    runtimeForFiles(['new.live.spec.ts'], entries, options),
    runtimeForFiles([source], [...entries, ...entries], options),
    runtimeForFiles([source], entries, { ...options, read: () => 'changed source' }),
    runtimeForFiles([source], entries),
    runtimeForFiles([source], [], options),
  ]) {
    assert.equal(runtime.mode, 'full')
    assert(runtime.services.includes('workspace'))
    assert(runtime.data.includes('scenario-fixtures'))
  }
  assert(productionInputsChanged(''))
  assert(
    productionInputsChanged(
      JSON.stringify({ changes: [{ paths: ['frontend/core/ui/Example.tsx'] }] }),
    ),
  )
  assert(
    !productionInputsChanged(
      JSON.stringify({ changes: [{ paths: ['.github/workflows/e2e-scenarios.yml'] }] }),
    ),
  )
})
test('已证明场景复用同域环境，未知场景保持其完整覆盖', () => {
  const files = [
    'a.live.spec.ts',
    'b.live.spec.ts',
    'c.live.spec.ts',
    'd.live.spec.ts',
    'e.live.spec.ts',
    'f.live.spec.ts',
    'g.live.spec.ts',
  ]
  const runtimes = Object.fromEntries(files.slice(0, 3).map((file) => [file, { mode: 'closed' }]))
  const plan = layout(files, {}, runtimes)
  const baseline = layout(files)
  assert(
    Math.max(...plan.shards.map((shard) => shard.estimatedMs)) <=
      Math.max(...baseline.shards.map((shard) => shard.estimatedMs)),
  )
  if (plan.strategy === 'cost-checked-environment-reuse')
    assert.deepEqual(plan.shards[3].files.sort(), files.slice(0, 3))
  assert.deepEqual(plan.shards.flatMap((shard) => shard.files).sort(), files)
})

test('同双worker冷启动历史阻止廉价游客片挤占全栈容量', async () => {
  const { readFileSync } = await import('node:fs')
  const history = JSON.parse(readFileSync('scripts/ci/frontend-browser-history.json'))
  assert.equal(history.workers, 2)
  assert.deepEqual(
    history.sources.map((row) => row.round),
    [25, 26, 27, 28],
  )
  const files = Object.keys(history.timings)
  const closed = Object.fromEntries(
    [
      'community/about.live.spec.ts',
      'community/doc/read.live.spec.ts',
      'community/changelog/read.live.spec.ts',
      'community/kanban/board.live.spec.ts',
      'community/post/read.live.spec.ts',
    ].map((file) => [file, { mode: 'closed' }]),
  )
  const full = layout(files, history.timings, {}, history.overheads)
  const selected = layout(files, history.timings, closed, history.overheads)
  assert(
    Math.max(...selected.shards.map((row) => row.estimatedMs)) <=
      Math.max(...full.shards.map((row) => row.estimatedMs)),
  )
  assert(
    selected.shards.reduce((sum, row) => sum + row.estimatedMs, 0) <=
      full.shards.reduce((sum, row) => sum + row.estimatedMs, 0),
  )
  assert.equal(selected.strategy, 'balanced-full-environments')
})
