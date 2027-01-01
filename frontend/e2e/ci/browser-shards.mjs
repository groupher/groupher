import { strict as assert } from 'node:assert'
import { createHash } from 'node:crypto'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

// 53143556360、53144593884 的文件耗时与各片准备耗时用于平衡 4 台 runner。
// 新文件默认进入第 3 片。每个文件始终由一个 worker 串行执行。
const shardIds = ['1', '2', '3', '4']
const groups = {
  1: ['workspace/monitor', 'community/inbox', 'workspace/kanban'],
  2: [
    'community/post/interactions',
    'workspace/widget-installation',
    'workspace/info',
    'workspace/docs-marker',
    'community/about',
    'community/post/read',
    'community/changelog/read',
  ],
  4: [
    'community/post/regressions',
    'community/private-ticket',
    'community/post/detail-ssr',
    'community/post/comment-page',
  ],
}
const files = Object.entries(groups).flatMap(([shard, names]) =>
  names.map((name) => [name + '.live.spec.ts', shard]),
)

export function shardFiles(shard) {
  const match = '**/*.live.spec.ts'
  if (!shard) return { testMatch: match }
  assert(shardIds.includes(shard), '无效浏览器分片')
  if (shard === '3') return { testMatch: match, testIgnore: files.map(([file]) => '**/' + file) }
  return {
    testMatch: files.filter(([, owner]) => owner === shard).map(([file]) => '**/' + file),
  }
}

const digest = (value) => createHash('sha256').update(JSON.stringify(value)).digest('hex')

export function merge(shards, identity) {
  assert.equal(shards.length, shardIds.length)
  const { plan, inventory } = shards[0]
  assert.equal(plan.candidate, identity.commit)
  assert.equal(plan.baseline, identity.base)
  const expected = new Map()
  for (const { key, file } of inventory) {
    assert(key && file && !expected.has(key), '重复或缺失场景标识')
    expected.set(key, file)
  }
  assert(expected.size)
  const samples = []
  const first = shards[0].report
  for (const [index, entry] of shards.entries()) {
    const { report } = entry
    assert.deepEqual(entry.plan, plan)
    assert.deepEqual(entry.inventory, inventory)
    assert.deepEqual(report.toolchain, first.toolchain)
    for (const [field, value] of Object.entries({
      version: 1,
      workflow: identity.workflow,
      run: identity.run,
      attempt: identity.attempt,
      job: 'scenarios',
      check: 'e2e',
      side: 'candidate',
      mode: 'full',
      commit: identity.commit,
      revision: plan.revision,
      plan: plan.id,
      lockfile: first.lockfile,
      workers: 2,
      status: 0,
    }))
      assert.equal(report[field], value, field)
    assert.equal(report.artifact, digest(report.samples))
    assert(report.samples.length && Number.isFinite(report.durationMs))
    for (const sample of report.samples) {
      const { key, file } = sample
      assert.equal(expected.get(key), file, '漏采、重复或文件不匹配 ' + key)
      assert.equal(files.find(([name]) => name === file)?.[1] ?? '3', String(index + 1))
      assert.equal(sample.attempt, 0)
      assert.equal(sample.status, 'passed', key)
      expected.delete(key)
      samples.push({ ...sample, shard: index + 1 })
    }
  }
  assert.deepEqual([...expected.keys()], [], '缺少原生场景')
  return {
    ...first,
    durationMs: Math.max(...shards.map(({ report }) => report.durationMs)),
    samples,
    artifact: digest(samples),
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [source, output] = process.argv.slice(2)
  const read = (path) => JSON.parse(readFileSync(path, 'utf8'))
  const shards = shardIds.map((shard) => {
    const root = join(source, 'e2e-evidence-' + process.env.GITHUB_RUN_ATTEMPT + '-' + shard)
    return {
      plan: read(join(root, 'scenario-plan.json')),
      inventory: read(join(root, 'inventory.json')),
      report: read(join(root, 'full-e2e/e2e/report.json')),
    }
  })
  const report = merge(shards, {
    workflow: process.env.GITHUB_WORKFLOW,
    run: process.env.GITHUB_RUN_ID,
    attempt: process.env.GITHUB_RUN_ATTEMPT,
    commit: process.env.SCENARIO_HEAD,
    base: process.env.APPROVED_BASE,
  })
  mkdirSync(join(output, 'full-e2e/e2e'), { recursive: true })
  writeFileSync(join(output, 'scenario-plan.json'), JSON.stringify(shards[0].plan))
  writeFileSync(join(output, 'full-e2e/e2e/report.json'), JSON.stringify(report))
}
