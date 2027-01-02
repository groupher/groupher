#!/usr/bin/env bun
// 从当前 reusable 配置及本轮原生分片清单展开 DAG；成本来源逐节点保留，绝不当作线上实测。
import { readFileSync, writeFileSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { resolve } from 'node:path'
import { verifyPlan } from './pr-plan.mjs'
import { selectionPlan } from './frontend-vitest-report.mjs'

const [planFile, backendFile, browserFile, historicalFile, output] = process.argv.slice(2)
if (!output)
  throw Error(
    'Usage: bun scripts/ci/pr-dag.mjs PLAN BACKEND_PLAN BROWSER_PLAN HISTORICAL_SNAPSHOT OUTPUT',
  )
const read = (p) => JSON.parse(readFileSync(p, 'utf8'))
const plan = verifyPlan(read(planFile))
const backend = read(backendFile)
const browser = read(browserFile)
const historical = read(historicalFile)
const oldJobs = historical.jobs.jobs || historical.jobs
const durations = new Map(
  oldJobs
    .filter((j) => j.conclusion === 'success')
    .map((j) => [j.name, (Date.parse(j.completed_at) - Date.parse(j.started_at)) / 1000]),
)
const nodes = []
const workflows = new Map()
const rootFile = '.github/workflows/pr-verification.yml'
const history = read('scripts/ci/frontend-vitest-history.json').timings
const nativeVitest = selectionPlan(null, '.playwright/ci-dag-vitest').files
const vitestFiles = plan.targets.vitest.includes('full-suite') ? nativeVitest : plan.targets.vitest
const observed = Object.values(history)
  .filter((n) => Number.isFinite(n) && n > 0)
  .sort((a, b) => a - b)
const fallback = observed[Math.floor(observed.length / 2)] || 1000
const vitestWork = vitestFiles.reduce((sum, file) => sum + (history[file] || fallback), 0) / 2
const vitestCount = plan.scheduling.vitest.count
if (![1, 2].includes(vitestCount)) throw Error('Unrecognized trusted Vitest shard count')
const required = (file, id, inputs = {}) => {
  const scope = inputs['ci-scope'] || 'all'
  if (file.endsWith('/backend-prepare.yml'))
    return (inputs.stage || 'all') === 'all' || id === inputs.stage
  if (file.endsWith('/backend-tests.yml')) {
    if (id === 'plan')
      return scope === 'plan' || (!inputs['shared-plan'] && ['all', 'test'].includes(scope))
    if (['setup_dev', 'setup_test'].includes(id))
      return (
        !inputs['shared-compiled'] &&
        (scope === 'all' || scope === (id === 'setup_dev' ? 'dev' : 'test'))
      )
    const group = id === 'validate' ? 'dev' : id === 'contracts' ? 'contracts' : 'test'
    if (scope !== 'all' && scope !== group) return false
  }
  if (file.endsWith('/graphql-contract.yml') && scope !== 'all' && scope !== id) return false
  if (file.endsWith('/frontend-vitest.yml') && id === 'history') return false
  if (file.endsWith('/e2e-scenarios.yml')) {
    if (id === 'prepare-backend') return !inputs['shared-compiled'] && scope !== 'plan'
    if (id === 'prepare-database') return !inputs['shared-database'] && scope !== 'plan'
    if (id === 'layout') return scope !== 'execute'
    if (['scenarios', 'summary'].includes(id)) return scope !== 'plan'
  }
  if (file === rootFile) {
    if (id === 'prepare-dev')
      return (
        plan.targets.backendCapabilities.includes('validate') ||
        plan.domains.browser.selected ||
        plan.graphqlSchema
      )
    if (id === 'backend-plan') return plan.domains.backend.selected
    if (id === 'backend-dev') return plan.targets.backendCapabilities.includes('validate')
    if (id === 'backend-test')
      return plan.targets.backendCapabilities.some((x) =>
        ['native', 'integration', 'search'].includes(x),
      )
    if (id === 'backend-contracts') return plan.targets.backendCapabilities.includes('contracts')
    if (id === 'graphql-schema') return plan.domains.graphql.selected && plan.graphqlSchema
    if (id === 'graphql-replay') return plan.domains.graphql.selected && plan.graphqlRuntime
    if (id === 'graphql-operations') return plan.domains.graphql.selected
    if (id.startsWith('browser-')) return plan.domains.browser.selected
    if (id === 'prepare-test') return plan.domains.backend.selected || plan.graphqlRuntime
    if (id.startsWith('build-')) return plan.buildTargets.includes(id.slice(6))
    if (plan.domains[id]) return plan.domains[id].selected
  }
  if (
    file.endsWith('/backend-tests.yml') &&
    ['validate', 'integration', 'contracts', 'search'].includes(id)
  )
    return plan.targets.backendCapabilities.includes(id)
  if (id === 'deploy' || id.startsWith('deploy-')) return false
  if (file.endsWith('/graphql-contract.yml') && ['schema', 'replay'].includes(id))
    return plan.graphqlRuntime
  if (file.endsWith('/e2e.yml') && id.startsWith('e2e-'))
    return plan.targets.e2e.includes(id.slice(4))
  if (file.endsWith('/frontend-linter.yml') && id === 'react-doctor')
    return plan.targets.reactDoctor.length > 0
  return true
}
const variants = (file, id, job) => {
  if (file.endsWith('/backend-tests.yml') && id === 'test') return backend.matrix
  if (file.endsWith('/e2e-scenarios.yml') && id === 'scenarios')
    return browser.shards.map((s) => ({ shard: s.id }))
  if (file.endsWith('/frontend-vitest.yml') && id === 'shards')
    return Array.from({ length: vitestCount }, (_, i) => ({ index: i + 1 }))
  if (file.endsWith('/frontend-linter.yml') && ['quality', 'react-doctor'].includes(id))
    return plan.targets[id === 'quality' ? 'frontend' : 'reactDoctor'].map((target) => ({ target }))
  const matrix = job.strategy?.matrix
  if (!matrix) return [{}]
  if (typeof matrix !== 'object') throw Error(`未展开动态矩阵 ${file}/${id}`)
  if (matrix.include && Object.keys(matrix).length === 1) return matrix.include
  let result = [{}]
  for (const [key, values] of Object.entries(matrix)) {
    if (key === 'exclude' || key === 'include') continue
    if (!Array.isArray(values)) throw Error(`未知矩阵 ${file}/${id}/${key}`)
    result = result.flatMap((row) => values.map((value) => ({ ...row, [key]: value })))
  }
  if (matrix.exclude)
    result = result.filter(
      (row) =>
        !matrix.exclude.some((excluded) =>
          Object.entries(excluded).every(([k, v]) => row[k] === v),
        ),
    )
  return [...result, ...(matrix.include || [])]
}
const cost = (id, name, matrix) => {
  if (id.includes('/test[') && id.startsWith('backend-test/')) {
    const shard = backend.matrix.find((s) => s.partition === matrix.partition)
    return {
      dur: 35 + shard.estimatedUs / 1e6,
      source: 'backend-native-cost-history+35s-preparation-estimate',
      phases: {
        preparationEstimateSeconds: 35,
        executionHistoricalSeconds: shard.estimatedUs / 1e6,
      },
    }
  }
  if (id.startsWith('browser-execution/scenarios[')) {
    const shard = browser.shards.find((s) => s.id === matrix.shard)
    return {
      dur: 60 + shard.estimatedMs / 1000,
      source: 'browser-native-layout+60s-preparation-estimate',
      phases: {
        preparationEstimateSeconds: 60,
        executionHistoricalSeconds: shard.estimatedMs / 1000,
      },
    }
  }
  if (id.startsWith('vitest/shards['))
    return {
      dur: 30 + vitestWork / 1000 / vitestCount,
      source: 'vitest-file-history/2-workers+30s-preparation-estimate',
      phases: {
        preparationEstimateSeconds: 30,
        executionHistoricalSeconds: vitestWork / 1000 / vitestCount,
      },
    }
  if (id.startsWith('prepare-') || id.includes('/template_test/'))
    return {
      dur: id.endsWith('/template') ? 25 : 60,
      source: 'split-producer-explicit-estimate-template25s-compile60s-including-transfer',
    }
  const previousName = name
    .replace(/^backend-(?:dev|test|contracts) \/ /, 'backend / ')
    .replace(/^graphql-(?:schema|replay|operations) \/ /, 'graphql / ')
    .replace(/^browser-(?:plan|execution) \/ /, 'browser / ')
  if (durations.has(previousName))
    return {
      dur: durations.get(previousName),
      source: 'previous-CI-job-observed-unadjusted',
      previousName,
      phases: {
        observedUndecomposedSeconds: durations.get(previousName),
        preparationExecutionOverlapUnknown: true,
      },
    }
  return { dur: 8, source: 'new-or-renamed-job-8s-explicit-estimate' }
}
function expand(file, prefix = '', parents = [], inputs = {}) {
  const text = readFileSync(file, 'utf8')
  workflows.set(file, createHash('sha256').update(text).digest('hex'))
  const config = Bun.YAML.parse(text)
  const expanded = new Map()
  const pending = new Set()
  function visit(id) {
    if (expanded.has(id)) return expanded.get(id)
    if (pending.has(id)) throw Error(`Cyclic workflow ${file}/${id}`)
    const job = config.jobs[id]
    if (!job) throw Error(`Missing needs ${file}/${id}`)
    if (!required(file, id, inputs)) {
      expanded.set(id, [])
      return []
    }
    pending.add(id)
    const needs = typeof job.needs === 'string' ? [job.needs] : job.needs || []
    const deps = [...new Set([...parents, ...needs.flatMap(visit)])]
    let ids
    if (job.uses?.startsWith('./.github/workflows/')) {
      ids = expand(job.uses.slice(2), `${prefix}${id}/`, deps, job.with || {})
    } else {
      ids = variants(file, id, job).map((matrix) => {
        const suffix = Object.keys(matrix).length
          ? `[${matrix.partition || matrix.target || matrix.shard || matrix.index || Object.values(matrix).join(',')}]`
          : ''
        const key = `${prefix}${id}${suffix}`
        let display = job.name || id
        display = display
          .replace(/\$\{\{\s*matrix\.([\w-]+)\s*\}\}/g, (_, k) => matrix[k])
          .replace(/\$\{\{\s*needs\.history\.outputs\.count\s*\}\}/g, String(vitestCount))
          .replace(
            /\$\{\{\s*inputs\.environment\s*\}\}/g,
            prefix.startsWith('prepare-dev') ? 'dev' : 'test',
          )
        const name = prefix ? `${prefix.replaceAll('/', ' / ')}${display}` : display
        nodes.push({
          id: key,
          name,
          file,
          job: id,
          matrix,
          inputs,
          deps,
          group: `${prefix}${id}`,
          maxParallel: job.strategy?.['max-parallel'] || null,
          ...cost(key, name, matrix),
          order: nodes.length,
        })
        return key
      })
    }
    expanded.set(id, ids)
    pending.delete(id)
    return ids
  }
  return Object.keys(config.jobs).flatMap(visit)
}
expand(rootFile)
const byId = new Map(nodes.map((j) => [j.id, j]))
for (const node of nodes)
  for (const dependency of node.deps)
    if (!byId.has(dependency)) throw Error(`Missing dependency ${dependency}`)
const report = {
  schema: 1,
  planId: plan.id,
  mode: plan.mode,
  workflows: Object.fromEntries(workflows),
  jobs: nodes,
  unmeasuredJobs: nodes
    .filter((job) => job.source === 'new-or-renamed-job-8s-explicit-estimate')
    .map(({ id, name }) => ({ id, name })),
  targetCertification: false,
  native: {
    backendFiles: plan.domains.backend.selected ? backend.files.length : 0,
    backendShards: plan.domains.backend.selected ? backend.matrix.length : 0,
    vitestFiles: plan.domains.vitest.selected ? vitestFiles.length : 0,
    vitestShards: plan.domains.vitest.selected ? vitestCount : 0,
    browserShards: plan.domains.browser.selected ? browser.shards.length : 0,
  },
  limitations: [
    '当前配置真实needs和原生矩阵，成本为上一轮未调整实测与显式估计的混合，不是本轮CI实测',
    '旧成功job成本保留未分离准备与编译，新增共享生产者可能重复计入；该保守场景不得作为净节省或达标证明',
    '后端历史用例累计仅作墙钟近似、浏览器60秒、Vitest30秒、新生产者60秒均需本轮CI实测验证',
    '失败或取消job不作为成功成本；未测节点的8秒仅为结构回放占位，含此类节点的总时长不能签性能目标',
    '平台runner创建/启动延迟及计费额度未可得，不提供不可核实金额',
    '所有部署job按统一workflow_call语义排除，独立发布与定时不属于此PR图',
  ],
}
writeFileSync(output, JSON.stringify(report, null, 2) + '\n')
console.log(JSON.stringify({ output: resolve(output), jobs: nodes.length, ...report.native }))
