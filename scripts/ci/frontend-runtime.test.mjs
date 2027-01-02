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
    runtimeForFiles([source], entries, { productionChanged: true }),
    runtimeForFiles([source], [], options),
  ]) {
    assert.equal(runtime.mode, 'full')
    assert(runtime.services.includes('workspace'))
    assert(runtime.data.includes('scenario-fixtures'))
  }
  assert(productionInputsChanged(''))
  assert(
    productionInputsChanged(
      JSON.stringify({ changes: [{ paths: ['frontend/e2e/fixtures/users.ts'] }] }),
    ),
  )
  assert(!productionInputsChanged(JSON.stringify({ changes: [{ paths: ['docs/example.md'] }] })))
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

test('普通生产业务不改变已证明服务闭包，全部20文件按服务分组无重漏', async () => {
  const { registry } = await import('../../frontend/e2e/ci/runtime-plan.mjs')
  const { readdirSync, readFileSync } = await import('node:fs')
  assert.equal(
    productionInputsChanged(
      JSON.stringify({
        changes: [
          {
            paths: [
              'frontend/community/src/unit/Post/index.tsx',
              'backend/api/lib/groupher_server/cms/communities/query.ex',
            ],
          },
        ],
      }),
    ),
    false,
  )
  const files = readdirSync('frontend/e2e/scenarios', { recursive: true }).filter((f) =>
    f.endsWith('.live.spec.ts'),
  )
  assert.equal(files.length, 20)
  const runtimes = Object.fromEntries(
    files.map((file) => [file, runtimeForFiles([file], registry(), { productionChanged: false })]),
  )
  assert(files.every((file) => runtimes[file].mode === 'closed'))
  const history = JSON.parse(readFileSync('scripts/ci/frontend-browser-history.json'))
  for (const count of [2, 3, 4]) {
    const plan = layout(files, history.timings, runtimes, history.overheads, count)
    assert.equal(plan.strategy, 'service-groups-then-cost')
    assert.deepEqual(plan.shards.flatMap((s) => s.files).sort(), files.sort())
    for (const shard of plan.shards)
      assert.equal(
        new Set(shard.files.map((f) => runtimes[f].services.includes('workspace'))).size,
        1,
      )
  }
})

test('消费端拒绝源码漂移或少声明服务，不静默借用其他服务', async () => {
  const { registry, runtimeForShard } = await import('../../frontend/e2e/ci/runtime-plan.mjs')
  const { mkdtempSync, readFileSync, writeFileSync, rmSync } = await import('node:fs')
  const { tmpdir } = await import('node:os')
  const { join } = await import('node:path')
  const directory = mkdtempSync(join(tmpdir(), 'groupher-runtime-'))
  const path = join(directory, 'plan.json')
  const previous = { CI: process.env.CI, SCENARIO_SHARD_PLAN: process.env.SCENARIO_SHARD_PLAN }
  const file = 'frontend/e2e/scenarios/' + source
  const runtime = runtimeForFiles([source], registry(), { productionChanged: false })
  const plan = {
    infrastructureUnknown: false,
    sourceIdentity: { [file]: createHash('sha256').update(readFileSync(file)).digest('hex') },
    shards: [{ id: '1', files: [source], runtime }],
  }
  try {
    process.env.CI = 'true'
    process.env.SCENARIO_SHARD_PLAN = path
    writeFileSync(path, JSON.stringify(plan))
    assert.deepEqual(runtimeForShard('1'), runtime)
    writeFileSync(
      path,
      JSON.stringify({
        ...plan,
        shards: [{ ...plan.shards[0], runtime: { ...runtime, services: ['community'] } }],
      }),
    )
    assert.throws(() => runtimeForShard('1'), /服务需求与独立复算不符/)
    writeFileSync(path, JSON.stringify({ ...plan, sourceIdentity: { [file]: '0'.repeat(64) } }))
    assert.throws(() => runtimeForShard('1'), /服务计划源码漂移/)
  } finally {
    for (const [key, value] of Object.entries(previous))
      if (value === undefined) delete process.env[key]
      else process.env[key] = value
    rmSync(directory, { recursive: true, force: true })
  }
})

test('正式CI与本地共享Search/Inbox及服务判定，单片和动态布局不靠固定片号', async () => {
  const { shardRequirements } = await import('../../frontend/e2e/ci/runtime-plan.mjs')
  const files = [
    'workspace/info.live.spec.ts',
    'community/search.live.spec.ts',
    'community/inbox.live.spec.ts',
  ]
  const plan = {
    files,
    shards: [
      {
        id: 'one',
        files: [files[0]],
        runtime: {
          services: ['phoenix', 'auth', 'community', 'workspace'],
          data: ['home', 'scenario-fixtures'],
        },
      },
      {
        id: 'two',
        files: [files[1]],
        runtime: { services: ['phoenix', 'auth', 'community'], data: ['home', 'search-ownership'] },
      },
      {
        id: 'three',
        files: [files[2]],
        runtime: { services: ['phoenix', 'auth', 'community'], data: ['home', 'search-ownership'] },
      },
    ],
  }
  const first = shardRequirements(plan, 'one'),
    second = shardRequirements(plan, 'two'),
    third = shardRequirements(plan, 'three')
  assert.equal(first.inbox, false)
  assert.equal(first.inboxCases, false)
  assert.equal(second.inbox, true)
  assert.equal(second.inboxCases, false)
  assert.equal(third.inbox, true)
  assert.equal(third.inboxCases, true)
  assert.equal(second.bs2, true)
  assert.equal(third.bs3, true)
  assert.equal(shardRequirements(plan, 'single').inboxCases, true)
  assert.throws(() => shardRequirements(plan, 'missing'))
})
