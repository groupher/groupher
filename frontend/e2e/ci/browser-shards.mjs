import { strict as assert } from 'node:assert'
import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'

// 文件保持内部串行；Monitor 与 Inbox 固定第 1 片以保留独立状态核验。
const shardIds = ['1', '2', '3', '4']
const pinned = ['workspace/monitor.live.spec.ts', 'community/inbox.live.spec.ts']

/** 用同双worker历史与文件内串行约束估计片尾；环境归组不得增加关键尾部或总成本。 */
export function layout(files, timings = {}, runtimes = {}, overheads = {}, count = 4) {
  assert(Number.isInteger(count) && count >= 2 && count <= 4, '无效浏览器容量')
  const shardIds = Array.from({ length: count }, (_, index) => String(index + 1))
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
  // 服务先分组：Workspace页面不能混入只需Community的runner。
  // 在每个服务组内部用同双worker历史做LPT；未知需求保留全服务。
  if (files.every((file) => runtimes[file]?.services?.length)) {
    const groups = [
      files.filter((file) => runtimes[file].services.includes('workspace')),
      files.filter((file) => !runtimes[file].services.includes('workspace')),
    ].filter((group) => group.length)
    const candidates = []
    for (let firstCount = 1; firstCount < count; firstCount++) {
      const capacities = groups.length === 1 ? [count] : [firstCount, count - firstCount]
      if (groups.some((group, index) => group.length < capacities[index])) continue
      const grouped = shardIds.map((id) => ({ id, files: [], estimatedMs: overhead(id) }))
      let offset = 0
      groups.forEach((group, groupIndex) => {
        const targets = grouped.slice(offset, offset + capacities[groupIndex])
        offset += capacities[groupIndex]
        for (const file of [...group].sort(
          (a, b) =>
            Number(b === 'workspace/monitor.live.spec.ts') -
              Number(a === 'workspace/monitor.live.spec.ts') ||
            cost(b) - cost(a) ||
            a.localeCompare(b),
        )) {
          const empty = targets.filter((shard) => !shard.files.length)
          const chosen = (empty.length ? empty : targets).reduce((least, next) =>
            estimate({ ...next, files: [...next.files, file] }) <
            estimate({ ...least, files: [...least.files, file] })
              ? next
              : least,
          )
          chosen.files.push(file)
          chosen.estimatedMs = estimate(chosen)
        }
      })
      candidates.push(grouped)
      if (groups.length === 1) break
    }
    assert(candidates.length, '服务分组容量不足')
    candidates.sort(
      (a, b) =>
        Math.max(...a.map((row) => row.estimatedMs)) -
          Math.max(...b.map((row) => row.estimatedMs)) ||
        a.reduce((sum, row) => sum + row.estimatedMs, 0) -
          b.reduce((sum, row) => sum + row.estimatedMs, 0),
    )
    return {
      version: 1,
      files: [...files].sort(),
      strategy: 'service-groups-then-cost',
      shards: candidates[0],
      serviceCandidates: candidates.map((shards) => ({
        workspaceShards: shards.filter((shard) =>
          shard.files.some((file) => runtimes[file].services.includes('workspace')),
        ).length,
        executionMs: Math.max(...shards.map((shard) => shard.estimatedMs)),
        runnerExecutionMs: shards.reduce((sum, shard) => sum + shard.estimatedMs, 0),
        shards,
      })),
    }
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
        assign(file, shards[count - 1])
    for (const file of files
      .filter((file) => !pinned.includes(file) && (!isolate || !closed.includes(file)))
      .sort((a, b) => cost(b) - cost(a) || a.localeCompare(b))) {
      const candidates = isolate ? shards.slice(0, count - 1) : shards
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
  assert(shards.length >= 2 && shards.length <= 4)
  const { plan, inventory, layout: allocation } = shards[0]
  assert.equal(allocation.shards.length, shards.length)
  if (allocation.shards.some((shard) => shard.runtime)) {
    assert(
      allocation.sourceIdentity && Object.keys(allocation.sourceIdentity).length,
      '缺少服务计划源码身份',
    )
    assert.equal(allocation.runtimeDigest, digest(allocation.sourceIdentity))
    for (const [file, hash] of Object.entries(allocation.sourceIdentity))
      assert.equal(
        createHash('sha256').update(readFileSync(file)).digest('hex'),
        hash,
        '汇总源码漂移 ' + file,
      )
  }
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
      assert.equal(entry.runtime.runtimeDigest, allocation.runtimeDigest)
      const starts = entry.runtime.serviceStarts
      assert(Array.isArray(starts), '缺少实际服务启动收据')
      assert.deepEqual(
        starts.map((row) => row.service).sort(),
        [...allocation.shards[index].runtime.services].sort(),
      )
      for (const row of starts) {
        assert.equal(row.run, identity.run)
        assert.equal(row.attempt, report.attempt)
        assert.equal(row.head, identity.commit)
        assert(Number.isInteger(row.pid) && Number.isInteger(row.port))
      }
      if (entry.services) {
        assert.deepEqual(
          entry.services.filter((row) => row.event === 'service.start'),
          starts,
        )
        for (const start of starts)
          assert.equal(
            entry.services.filter(
              (row) =>
                row.event === 'service.exit' &&
                row.service === start.service &&
                row.pid === start.pid,
            ).length,
            1,
            '服务退出记录缺失或重复',
          )
        assert(!entry.services.some((row) => row.event === 'service.spawn-error'), '服务启动失败')
      } else throw Error('缺少完整服务进程日志')
      assert.equal(entry.runtime.homePrepared, true)
      const home = entry.runtime.homeObservation
      assert.equal(home?.complete, true, '缺少完整Home区间核销')
      assert(entry.home?.counts && entry.home?.monitor?.length, '缺少独立重算的Home原始证据')
      assert.deepEqual(home, entry.home.summary, 'Home运行收据与实际summary不符')
      for (const [key, value] of Object.entries(entry.home.counts))
        assert.deepEqual(home[key], value, 'Home原始计数与运行收据不符 ' + key)
      assert.equal(home.run, identity.run)
      assert.equal(home.attempt, Number(report.attempt))
      assert.equal(home.shard, String(index + 1))
      assert.equal(home.prepareCalls, 0)
      assert.equal(home.initializationCalls, 0)
      assert.equal(home.initializationSuccesses, 0)
      assert.equal(home.failures, 0)
      assert.equal(home.restores, 1)
      assert(home.checkpoints >= 2 && home.monitorSamples > 0 && /^[0-9a-f]{64}$/.test(home.hash))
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
