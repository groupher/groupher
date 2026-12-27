import { isSystemRun } from './seed-run.ts'
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { join, relative } from 'node:path'
import { spawnSync } from 'node:child_process'

import { root } from './validate.mjs'

const require = createRequire(import.meta.url)
const valid = (value) =>
  typeof value === 'string' && /^[a-z][a-z0-9.-]*$/.test(value) && !(value in Object.prototype)
const unique = (values) => Array.isArray(values) && new Set(values).size === values.length

/** 发现只读取声明。用例模块顶层必须无副作用，所有动作放入 run。 */
export function discoverSystem(dir = join(root, 'scenarios/system')) {
  const units = new Map()
  if (!existsSync(dir)) return units
  for (const file of readdirSync(dir, { recursive: true }).sort()) {
    if (!file.endsWith('.system.ts')) continue
    const path = join(dir, file)
    const source = relative(root, path)
    const { key, steps, run, environment, seedUsers } = require(path)
    if (
      !valid(key) ||
      !unique(steps) ||
      !steps.length ||
      !steps.every(valid) ||
      typeof run !== 'function'
    )
      throw new Error(`无效 System 声明 ${source}`)
    if (
      (environment !== undefined && !['local', 'github'].includes(environment)) ||
      (seedUsers !== undefined && environment === undefined) ||
      (seedUsers !== undefined &&
        (!unique(seedUsers) ||
          !seedUsers.every(
            (alias) =>
              typeof alias === 'string' &&
              /^[a-z][a-z0-9-]{0,39}$/.test(alias) &&
              !['owner', 'editor', 'limited', 'guest'].includes(alias),
          )))
    )
      throw new Error(`无效 System 环境声明 ${source}`)
    if (units.has(key)) throw new Error(`重复 System 执行键 ${key}`)
    units.set(key, {
      key,
      source,
      steps,
      ...(environment ? { environment, seedUsers: seedUsers ?? [] } : {}),
    })
  }
  return units
}

/** 每个验收项只在所属目标的引用内解析，空步骤明确保留缺口。 */
export function bindSystem(entry, units, errors) {
  const { id, requirements, checks } = entry
  const refs = checks?.system?.tests ?? []
  if (!Array.isArray(refs)) return
  if (!Array.isArray(requirements) || !requirements.length) {
    errors.push(`${id} 缺少 System 验收项`)
    return
  }
  const names = new Set()
  for (const item of requirements) {
    const { name, required, steps } = item ?? {}
    if (
      typeof name !== 'string' ||
      !name.trim() ||
      names.has(name) ||
      !Array.isArray(required) ||
      required.length !== 1 ||
      required[0] !== 'system' ||
      !unique(steps) ||
      !steps.every(valid)
    ) {
      errors.push(`${id} 无效或重复验收项 ${name}`)
      continue
    }
    names.add(name)
    if (!steps.length) continue
    const matches = refs.filter((key) =>
      steps.every((step) => units.get(key)?.steps.includes(step)),
    )
    if (matches.length !== 1) {
      errors.push(`${id} 步骤缺失或归属不唯一 ${name}`)
      continue
    }
    const unit = units.get(matches[0])
    unit.requirements ??= []
    unit.requirements.push({ id, name, steps })
  }
  for (const key of refs) {
    const unit = units.get(key)
    if (unit && !unit.requirements?.some((item) => item.id === id))
      errors.push(`${id} 缺少对应验收项 ${key}`)
  }
}

async function runManaged(plan, unit, file, control) {
  const { executeLocal } = await import('../../scenarios/support/environment/runner.ts')
  return executeLocal(root, plan, unit, file, control)
}

/** 每个执行键只启动一次，只有显式声明 local 的用例接入受管环境。 */
export async function runSystem(
  plan,
  out,
  units = discoverSystem(),
  managed = runManaged,
  control,
) {
  const tasks = Object.entries(plan.selected.system ?? {})
  const shards = []
  for (const [key, task] of tasks) {
    const unit = units.get(key)
    if (
      !valid(key) ||
      key !== task.key ||
      !unit ||
      unit.source !== task.source ||
      unit.environment !== task.environment ||
      JSON.stringify(unit.seedUsers) !== JSON.stringify(task.seedUsers) ||
      JSON.stringify(unit.steps) !== JSON.stringify(task.steps)
    ) {
      shards.push({ shard: key, status: 1, reason: 'System 声明与计划不符', samples: [] })
      control?.progress?.(shards.length)
      continue
    }
    const directory = join(out, key)
    mkdirSync(directory)
    const file = join(directory, 'sample.json')
    const start = performance.now()
    let result
    if (control?.signal.aborted) {
      result = { status: 1, blocked: true, reason: 'System 已取消' }
    } else if (unit.environment) {
      try {
        result = await managed(plan, unit, file, control)
      } catch {
        result = { status: 1, stage: 'supervisor', reason: 'System 受管执行或清理失败' }
      }
    } else {
      const env = { ...process.env, SCENARIO_UNIT: JSON.stringify(unit), SCENARIO_SAMPLE: file }
      delete env.SCENARIO_SEED_RUN
      delete env.SCENARIO_INSTANCE_ID
      delete env.SCENARIO_HEAD
      delete env.GROUPHER_USER_TOKEN
      result = spawnSync(process.execPath, ['test', './scripts/scenarios/system.bun.ts'], {
        cwd: root,
        env,
        stdio: ['ignore', 'ignore', 'pipe'],
        encoding: 'utf8',
      })
    }
    const timedOut =
      result.status !== 0 && /this test timed out after \d+ms/.test(result.stderr ?? '')
    const samples = []
    let reason
    try {
      if (!existsSync(file)) reason = '缺少原生步骤结果'
      else {
        const sample = JSON.parse(readFileSync(file, 'utf8'))
        if (
          sample?.key !== key ||
          !Array.isArray(sample.steps) ||
          !['passed', 'failed'].includes(sample.status) ||
          sample.steps.some(
            (item) =>
              !unit.steps.includes(item?.step) || !['passed', 'failed'].includes(item.status),
          ) ||
          new Set(sample.steps.map((item) => item.step)).size !== sample.steps.length ||
          (sample.status === 'passed' &&
            (sample.steps.length !== unit.steps.length ||
              sample.steps.some((item) => item.status !== 'passed') ||
              sample.failure))
        ) {
          throw new Error('无效原生步骤结果')
        }
        if (timedOut && sample.failure?.type === 'interrupted') sample.failure.type = 'timeout'
        samples.push(sample)
      }
    } catch {
      reason = '无效原生步骤结果'
    }
    const clean =
      !unit.environment ||
      (result.cleanup === 'cleaned' && isSystemRun(result.run) && !!result.instanceId)
    const status =
      result.status === 0 && (samples[0]?.status !== 'passed' || !clean) ? 1 : (result.status ?? 1)
    shards.push({
      shard: task.key,
      source: unit.source,
      samples,
      status,
      ...(unit.environment
        ? {
            environment: unit.environment,
            ...(result.stage ? { stage: result.stage } : {}),
            ...(result.run ? { seedRun: result.run } : {}),
            ...(result.instanceId ? { instanceId: result.instanceId } : {}),
            ...(result.cleanup ? { cleanup: result.cleanup } : {}),
            ...(result.blocked ? { blocked: true } : {}),
          }
        : {}),
      ...(timedOut
        ? { reason: '原生用例超时' }
        : result.reason || reason
          ? { reason: result.reason || reason }
          : {}),
      durationMs: Math.round(performance.now() - start),
    })
    control?.progress?.(shards.length)
  }
  return {
    shards,
    status: shards.some((shard) => shard.status || !shard.samples.length) ? 1 : 0,
    samples: [],
  }
}

/** 按执行键独立落盘，缺失某一分片时汇总仍能检查其余证据。 */
export function writeSystemReports(out, report, shards) {
  for (const part of shards) {
    if (!valid(part.shard)) throw new Error('无效 System 分片键')
    const directory = join(out, part.shard)
    mkdirSync(directory, { recursive: true })
    const artifact = createHash('sha256').update(JSON.stringify(part.samples)).digest('hex')
    writeFileSync(
      join(directory, 'report.json'),
      JSON.stringify({ ...report, ...part, artifact }, null, 2),
    )
  }
}
