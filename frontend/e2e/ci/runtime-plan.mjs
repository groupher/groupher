import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'

const dependencies = {
  phoenix: [],
  auth: ['phoenix'],
  community: ['phoenix', 'auth'],
  workspace: ['phoenix', 'auth', 'community'],
}
export const allServices = Object.keys(dependencies)
const allData = ['home', 'scenario-fixtures', 'search-ownership']
const full = (reason) => ({ mode: 'full', reason, services: allServices, data: allData })
const digest = (value) => createHash('sha256').update(value).digest('hex')
export function registry() {
  return readdirSync('scenarios/registry')
    .filter((file) => file.endsWith('.json'))
    .sort()
    .flatMap((file) => JSON.parse(readFileSync(join('scenarios/registry', file), 'utf8')))
}

/** 声明只允许关闭已审阅的原生文件；缺失、漂移或运行时基础设施变更均回退。 */
export function runtimeForFiles(
  files,
  entries,
  { productionChanged = true, read = (file) => readFileSync(file) } = {},
) {
  if (productionChanged) return full('runtime-infrastructure-changed-or-unproven')
  const declarations = entries
    .filter((entry) => entry.checks?.e2e?.runtime)
    .flatMap((entry) =>
      Array.isArray(entry.checks.e2e.runtime)
        ? entry.checks.e2e.runtime
        : [entry.checks.e2e.runtime],
    )
  const selected = files.map((file) =>
    declarations.filter((declaration) => declaration.source === file),
  )
  if (!files.length || selected.some((matches) => matches.length !== 1))
    return full('missing-or-ambiguous-scenario-runtime')
  const services = new Set()
  const data = new Set()
  for (const [declaration] of selected) {
    if (
      declaration.closed !== true ||
      !declaration.services?.length ||
      !declaration.data?.length ||
      !declaration.proof ||
      !Object.keys(declaration.proof).length
    )
      return full('incomplete-scenario-runtime')
    if (!declaration.proof['frontend/e2e/scenarios/' + declaration.source])
      return full('missing-source-proof')
    try {
      if (Object.entries(declaration.proof).some(([file, hash]) => digest(read(file)) !== hash))
        return full('scenario-runtime-proof-changed')
    } catch {
      return full('scenario-runtime-proof-missing')
    }
    const add = (service) => {
      if (!dependencies[service]) throw Error('未知场景服务')
      if (services.has(service)) return
      services.add(service)
      dependencies[service].forEach(add)
    }
    try {
      declaration.services.forEach(add)
    } catch {
      return full('unknown-service-dependency')
    }
    if (declaration.data.some((item) => !allData.includes(item)))
      return full('unknown-data-dependency')
    declaration.data.forEach((item) => data.add(item))
  }
  // home 的现有 Seed 服务准入要求这三项；保留真实数据准备。
  if (data.has('home')) ['phoenix', 'auth', 'community'].forEach((service) => services.add(service))
  return {
    mode: 'closed',
    reason: 'declared-and-source-bound',
    services: allServices.filter((service) => services.has(service)),
    data: [...data].sort(),
  }
}

export function productionInputsChanged(planText, entries = []) {
  const proven = new Set(
    entries.flatMap((entry) => {
      const runtime = entry.checks?.e2e?.runtime
      return (Array.isArray(runtime) ? runtime : runtime ? [runtime] : []).flatMap((declaration) =>
        Object.keys(declaration.proof || {}),
      )
    }),
  )
  try {
    const plan = JSON.parse(planText)
    if (!Array.isArray(plan.changes)) return true
    return plan.changes.some(
      ({ paths }) =>
        !Array.isArray(paths) ||
        paths.some(
          (path) =>
            !proven.has(path) &&
            /^(frontend\/e2e\/(ci\/|fixtures\/|playwright)|local\/dev-hub\/src\/server\/(services|local-environment|seed\/ci)|\.github\/workflows\/e2e-scenarios|package.json$|pnpm-lock.yaml$)/.test(
              path,
            ),
        ),
    )
  } catch {
    return true
  }
}

/** 仅隔离CI片消费计划；其他入口保留完整服务。 */
export function runtimeForShard(shard = process.env.SCENARIO_E2E_SHARD) {
  if (!shard || process.env.CI !== 'true') return full('unsharded-or-local')
  const plan = JSON.parse(
    readFileSync(
      process.env.SCENARIO_SHARD_PLAN || '.playwright/scenarios/browser-shard-plan.json',
      'utf8',
    ),
  )
  assert(plan.sourceIdentity && Object.keys(plan.sourceIdentity).length, '缺少服务计划源码身份')
  for (const [file, hash] of Object.entries(plan.sourceIdentity))
    assert.equal(digest(readFileSync(file)), hash, '服务计划源码漂移 ' + file)
  const assigned = plan.shards.find((entry) => entry.id === shard)
  const runtime = assigned?.runtime
  assert.deepEqual(
    runtimeForFiles(assigned.files, registry(), { productionChanged: plan.infrastructureUnknown }),
    runtime,
    '服务需求与独立复算不符',
  )
  assert(runtime && ['closed', 'full'].includes(runtime.mode), '缺少浏览器运行时计划')
  assert(
    runtime.services.length && runtime.services.every((service) => allServices.includes(service)),
    '无效服务计划',
  )
  assert(runtime.data.includes('home'), '缺少场景数据准备')
  return runtime
}

/** 本地验收与正式CI共用场景文件/数据判定；业务选择不在此处展开。 */
export function shardRequirements(plan, shard) {
  const assigned =
    shard === 'single'
      ? {
          id: 'single',
          files: plan.files,
          runtime: {
            mode: 'full',
            services: allServices,
            data: [...new Set(plan.shards.flatMap((entry) => entry.runtime.data))],
          },
        }
      : plan.shards.find((entry) => entry.id === shard)
  assert(assigned?.runtime?.services?.length && assigned.runtime.data?.length, '缺少分片运行需求')
  return {
    ...assigned,
    inbox: assigned.runtime.data.includes('search-ownership'),
    inboxCases: assigned.files.includes('community/inbox.live.spec.ts'),
    bs2: shard === 'single' || shard === plan.shards[1]?.id,
    bs3: shard === 'single' || shard === plan.shards[Math.min(2, plan.shards.length - 1)]?.id,
  }
}
