import { createHash } from 'node:crypto'
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { performance } from 'node:perf_hooks'

const targets = JSON.parse(readFileSync(new URL('./load-targets.json', import.meta.url), 'utf8'))
export const loadTargetKeys = Object.keys(targets)

const percentile = (samples, fraction) =>
  samples.length ? samples[Math.ceil(samples.length * fraction) - 1] : null

/** 预热后按固定并发测量业务成功率、吞吐和延迟。 */
export async function loadWindow(request, { concurrency, seconds, warmup, minSamples }) {
  for (let i = 0; i < warmup; i++) {
    if (!(await request())) throw new Error('Load 预热的业务断言失败')
  }
  const started = performance.now()
  const deadline = started + seconds * 1000
  const samples = []
  let failures = 0
  await Promise.all(
    Array.from({ length: concurrency }, async () => {
      while (performance.now() < deadline) {
        const start = performance.now()
        const passed = await request().catch(() => false)
        if (passed) samples.push(performance.now() - start)
        else failures += 1
      }
    }),
  )

  const elapsed = performance.now() - started
  const ordered = samples.toSorted((a, b) => a - b)
  const requests = samples.length + failures
  return {
    status: failures
      ? 'execution-failed'
      : samples.length < minSamples
        ? 'insufficient-samples'
        : 'collected',
    metrics: {
      requests,
      successes: samples.length,
      failures,
      'failure-rate': requests ? failures / requests : null,
      'throughput-rps': requests / (elapsed / 1000),
      'p50-ms': percentile(ordered, 0.5),
      'p95-ms': percentile(ordered, 0.95),
      'p99-ms': percentile(ordered, 0.99),
      'elapsed-ms': elapsed,
    },
  }
}

function environment() {
  const id = process.env.GITHUB_RUN_ID
  if (
    process.env.CI !== 'true' ||
    process.env.GITHUB_ACTIONS !== 'true' ||
    !/^\d+$/.test(id ?? '') ||
    process.env.GROUPHER_E2E_SEED !== '1' ||
    process.env.DB_HOST !== '127.0.0.1' ||
    process.env.DB_NAME !== `groupher_e2e_${id}`
  ) {
    throw new Error('Load 需要已准备的 GitHub Actions 专属回环数据库')
  }
  if (process.env.E2E_COMMUNITY_URL !== 'http://community.groupher.localhost:3107') {
    throw new Error('Load 只接受本次 CI 的 Community loopback 服务')
  }
  return 'http://127.0.0.1:4001/graphql'
}

/** 将互不重叠的文章 ID 分配到各个负载目标。 */
export function loadCohorts(keys, ids) {
  const required = keys.reduce((sum, key) => {
    if (!targets[key]) throw new Error(`未知 Load target ${key}`)
    return sum + targets[key].distribution
  }, 0)
  const valid =
    Array.isArray(ids) && ids.every((id) => typeof id === 'string' && /^[1-9]\d*$/.test(id))
  if (!valid || ids.length !== required || new Set(ids).size !== required) {
    throw new Error('Load 夹具的文章数量、唯一性或身份无效')
  }

  let cursor = 0
  return new Map(
    keys.map((key) => {
      const count = targets[key].distribution
      const cohort = ids.slice(cursor, cursor + count)
      cursor += count
      return [key, cohort]
    }),
  )
}

function fixture(plan, side, round) {
  const result = JSON.parse(readFileSync(process.env.SCENARIO_LOAD_FIXTURE, 'utf8'))
  if (
    process.env.SCENARIO_LOAD_PHASE !== 'measure' ||
    result.version !== 1 ||
    result.plan !== plan ||
    result.side !== side ||
    result.round !== round ||
    result.community !== 'scenario-load'
  ) {
    throw new Error('Load 夹具的版本、社区或窗口身份与计划不匹配')
  }
  return result
}

/** 测量进程重启后互不重复的首次文章读取，不生成尾延迟估计。 */
export async function firstReads(ids, request) {
  const firstReadMs = []
  for (const id of ids) {
    const start = performance.now()
    if (await request(id).catch(() => false)) firstReadMs.push(performance.now() - start)
  }
  const successes = firstReadMs.length
  const failures = ids.length - successes
  return {
    status: failures ? 'execution-failed' : 'collected',
    firstReadMs,
    metrics: {
      requests: ids.length,
      successes,
      failures,
      'failure-rate': failures / ids.length,
      'mean-first-ms': successes ? firstReadMs.reduce((sum, ms) => sum + ms, 0) / successes : null,
    },
  }
}

/** 返回负载目标的固定维度，用于采集和完整性核对。 */
export function loadProfiles(key) {
  const target = targets[key]
  const cohort = { identity: 'guest', distribution: target.distribution }
  return [
    { ...cohort, cache: 'fresh-api', concurrency: 1 },
    ...target.profiles.map((profile) => ({ ...cohort, cache: 'warm', ...profile })),
  ]
}

async function measureLoad(plan, side, keys) {
  const graphql = environment()
  const prepared = fixture(plan, side, process.env.SCENARIO_LOAD_ROUND ?? '1')
  const cohorts = loadCohorts(keys, prepared.ids)
  const query = readFileSync(join(process.env.SCENARIO_GRAPHQL_DIR, 'Post.graphql'), 'utf8')
  const document = createHash('sha256').update(query).digest('hex')
  const request = async (innerId) => {
    const response = await fetch(graphql, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      redirect: 'error',
      body: JSON.stringify({
        query,
        operationName: 'Post',
        variables: { article: { community: prepared.community, thread: 'POST', innerId } },
      }),
      signal: AbortSignal.timeout(10_000),
    })
    if (!response.ok) return false
    const body = await response.json()
    return (
      !body.errors?.length &&
      body.data?.post?.innerId === innerId &&
      !!body.data.post.title &&
      !!body.data.post.body?.html
    )
  }

  return (await measureLoadProfiles(cohorts, request)).map((sample) => ({
    ...sample,
    document,
    comparison: { fixtureVersion: prepared.version, community: prepared.community },
  }))
}

/** Completes every first-read cohort before sending warm traffic to any target. */
export async function measureLoadProfiles(cohorts, request, measureWarm = loadWindow) {
  const samples = []
  for (const [key, ids] of cohorts) {
    const [dimensions] = loadProfiles(key)
    samples.push({ key, profiles: [{ dimensions, ...(await firstReads(ids, request)) }] })
  }

  for (const sample of samples) {
    const [, ...warm] = loadProfiles(sample.key)
    const ids = cohorts.get(sample.key)
    let index = 0
    for (const dimensions of warm) {
      try {
        const result = await measureWarm(() => request(ids[index++ % ids.length]), dimensions)
        sample.profiles.push({ dimensions, ...result })
      } catch {
        sample.profiles.push({ dimensions, status: 'execution-failed', reason: 'warmup-failed' })
      }
    }
    sample.status =
      sample.profiles.find(({ status }) => status !== 'collected')?.status ?? 'collected'
  }
  return samples
}

if (import.meta.main) {
  const [output, plan, side, ...keys] = process.argv.slice(2)
  const samples = await measureLoad(plan, side, keys)
  writeFileSync(output, JSON.stringify(samples, null, 2))
  if (samples.some((sample) => sample.status !== 'collected')) process.exitCode = 1
}
