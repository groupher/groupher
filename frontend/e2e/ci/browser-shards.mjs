import { strict as assert } from 'node:assert'
import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'

// 文件保持内部串行；Monitor 与 Inbox 固定第 1 片以保留独立状态核验。
const shardIds = ['1', '2', '3', '4']
const pinned = ['workspace/monitor.live.spec.ts', 'community/inbox.live.spec.ts']

/** 用同双worker历史与文件内串行约束估计片尾；环境归组不得增加关键尾部或总成本。 */
export function layout(files, timings = {}, runtimes = {}, overheads = {}) {
  assert(files.length > 0 && new Set(files).size === files.length, '浏览器文件清单为空或重复')
  const observed = Object.values(timings)
    .filter((ms) => Number.isFinite(ms) && ms > 0)
    .sort((a, b) => a - b)
  const fallback = observed.length ? observed[Math.floor(observed.length / 2)] : 20000
  const cost = (file) =>
    Number.isFinite(timings[file]) && timings[file] > 0 ? timings[file] : fallback
  const overhead = (id) =>
    Number.isFinite(overheads[id]) && overheads[id] >= 0
      ? overheads[id]
      : id === '2' || id === '3'
        ? fallback * 2
        : 0
  const estimate = (shard) => {
    const lanes = [0, 0]
    const ordered = [...shard.files].sort()
    const monitor = ordered.indexOf('workspace/monitor.live.spec.ts')
    if (monitor >= 0) ordered.unshift(...ordered.splice(monitor, 1))
    for (const file of ordered) lanes[lanes.indexOf(Math.min(...lanes))] += cost(file)
    return Math.max(...lanes) + overhead(shard.id)
  }
  const closed = files.filter((file) => runtimes[file]?.mode === 'closed' && !pinned.includes(file))
  const allocate = (isolate) => {
    const shards = shardIds.map((id) => ({ id, files: [], estimatedMs: overhead(id) }))
    const assign = (file, shard) => {
      shard.files.push(file)
      shard.estimatedMs = estimate(shard)
    }
    for (const file of files.filter((file) => pinned.includes(file)).sort()) assign(file, shards[0])
    if (isolate)
      for (const file of closed.sort((a, b) => cost(b) - cost(a) || a.localeCompare(b)))
        assign(file, shards[3])
    for (const file of files
      .filter((file) => !pinned.includes(file) && (!isolate || !closed.includes(file)))
      .sort((a, b) => cost(b) - cost(a) || a.localeCompare(b))) {
      const candidates = isolate ? shards.slice(0, 3) : shards
      const empty = candidates.filter((shard) => !shard.files.length)
      const chosen = (empty.length ? empty : candidates).reduce((least, next) =>
        estimate({ ...next, files: [...next.files, file] }) <
        estimate({ ...least, files: [...least.files, file] })
          ? next
          : least,
      )
      assign(file, chosen)
    }
    return shards
  }
  let shards = allocate(false)
  let strategy = 'balanced-full-environments'
  const total = (entries) => entries.reduce((sum, entry) => sum + entry.estimatedMs, 0)
  const tail = (entries) => Math.max(...entries.map((entry) => entry.estimatedMs))
  if (closed.length >= 3 && files.length - closed.length >= 3) {
    const isolated = allocate(true)
    if (
      isolated.every((shard) => shard.files.length) &&
      tail(isolated) <= tail(shards) &&
      total(isolated) <= total(shards)
    ) {
      shards = isolated
      strategy = 'cost-checked-environment-reuse'
    }
  }
  assert(
    shards.every((shard) => shard.files.length),
    '浏览器分片为空',
  )
  return { version: 1, files: [...files].sort(), strategy, shards }
}

export function shardFiles(shard) {
  if (!shard) return { testMatch: '**/*.live.spec.ts' }
  assert(shardIds.includes(shard), '无效浏览器分片')
  const plan = JSON.parse(
    readFileSync(
      process.env.SCENARIO_SHARD_PLAN || '.playwright/scenarios/browser-shard-plan.json',
      'utf8',
    ),
  )
  return {
    testMatch: plan.shards.find((entry) => entry.id === shard).files.map((file) => '**/' + file),
  }
}

const digest = (value) => createHash('sha256').update(JSON.stringify(value)).digest('hex')

export function merge(shards, identity) {
  assert.equal(shards.length, shardIds.length)
  const { plan, inventory, layout: allocation } = shards[0]
  assert.equal(allocation.shards.length, shards.length)
  assert.deepEqual([...new Set(inventory.map((row) => row.file))].sort(), allocation.files)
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
    assert.deepEqual(entry.layout, allocation)
    assert.deepEqual(report.toolchain, first.toolchain)
    for (const [field, value] of Object.entries({
      version: 1,
      workflow: identity.workflow,
      run: identity.run,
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
    assert(
      /^\d+$/.test(report.attempt) &&
        Number(report.attempt) >= 1 &&
        Number(report.attempt) <= Number(identity.attempt),
      '场景报告来自未来尝试',
    )
    if (entry.runtime) {
      assert.deepEqual(entry.runtime.runtime, allocation.shards[index].runtime)
      assert.equal(entry.runtime.homePrepared, true)
      assert.equal(entry.runtime.run, identity.run)
      assert.equal(entry.runtime.attempt, report.attempt)
      assert.equal(entry.runtime.head, identity.commit)
      assert.equal(entry.runtime.shard, String(index + 1))
    } else if (allocation.shards[index].runtime) throw Error('缺少数据准备收据')
    assert.equal(report.artifact, digest(report.samples))
    assert(report.samples.length && Number.isFinite(report.durationMs))
    for (const sample of report.samples) {
      const { key, file } = sample
      assert.equal(expected.get(key), file, '漏采、重复或文件不匹配 ' + key)
      assert(allocation.shards[index].files.includes(file), '场景在错误分片执行 ' + file)
      assert.equal(sample.attempt, 0)
      assert.equal(sample.status, 'passed', key)
      expected.delete(key)
      samples.push({ ...sample, shard: index + 1, shardAttempt: report.attempt })
    }
  }
  assert.deepEqual([...expected.keys()], [], '缺少原生场景')
  return {
    ...first,
    attempt: identity.attempt,
    durationMs: Math.max(...shards.map(({ report }) => report.durationMs)),
    samples,
    artifact: digest(samples),
  }
}
