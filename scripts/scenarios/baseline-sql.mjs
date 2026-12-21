import { execFileSync, spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { copyFileSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { parseArgs } from 'node:util'

import { same } from './gate.mjs'
const digest = (value) => createHash('sha256').update(JSON.stringify(value)).digest('hex')

const read = (file) => JSON.parse(readFileSync(file, 'utf8'))
const write = (file, data) => writeFileSync(file, JSON.stringify(data, null, 2) + '\n')

function verifyPlan({ id, ...payload }) {
  if (payload.version !== 1 || digest(payload) !== id) throw new Error('基线计划摘要不匹配')
}

/** 从目标版本实际登记的 SQL case 派生执行范围，保留原候选计划不变。 */
export function baselineSqlPlan(plan, definitions) {
  verifyPlan(plan)
  const selected = {}
  const unavailableCases = []
  for (const [key, unit] of Object.entries(plan.selected.sql ?? {})) {
    const definition = definitions.get(key)
    if (!definition) {
      unavailableCases.push(key)
      continue
    }
    selected[key] = {
      ...unit,
      source: definition.source,
      expectedSamples: definition.expectedSamples,
    }
  }
  if (same(selected, plan.selected.sql ?? {})) return { executionPlan: plan, unavailableCases }
  const { id: _id, ...payload } = plan
  const scenarios = Object.fromEntries(
    Object.entries(payload.scenarios).map(([id, checks]) => [
      id,
      {
        ...checks,
        ...(checks.sql ? { sql: checks.sql.filter((key) => Object.hasOwn(selected, key)) } : {}),
      },
    ]),
  )
  const derived = { ...payload, scenarios, selected: { ...payload.selected, sql: selected } }
  return { executionPlan: { id: digest(derived), ...derived }, unavailableCases }
}

/** 校验目标版本原始执行产物后，将真实样本关联回候选计划供已批准汇总器核销。 */
export function reconcileBaselineSql(plan, definitions, raw, identity) {
  const { executionPlan, unavailableCases } = baselineSqlPlan(plan, definitions)
  if (
    raw.version !== 1 ||
    raw.plan !== executionPlan.id ||
    raw.commit !== plan.baseline ||
    raw.revision !== plan.baseline ||
    raw.side !== 'baseline' ||
    raw.check !== 'sql' ||
    !Number.isInteger(raw.status) ||
    !Array.isArray(raw.samples) ||
    raw.artifact !== digest(raw.samples) ||
    Object.entries(identity).some(([key, value]) => raw[key] !== value) ||
    raw.samples.some(
      (sample) =>
        !sample ||
        !Object.hasOwn(executionPlan.selected.sql ?? {}, sample.key) ||
        !executionPlan.selected.sql[sample.key].expectedSamples.some((dimensions) =>
          same(dimensions, sample.dimensions),
        ),
    )
  )
    throw new Error('基线执行产物身份或摘要不匹配')
  if (executionPlan.id === plan.id) return raw

  return {
    ...raw,
    plan: plan.id,
    baselineExecution: {
      plan: executionPlan.id,
      runnerCommit: plan.baseline,
      unavailableCases,
    },
  }
}

if (import.meta.main) {
  const { values } = parseArgs({
    options: {
      plan: { type: 'string' },
      checkout: { type: 'string' },
      output: { type: 'string' },
    },
  })
  const checkout = resolve(values.checkout)
  const output = resolve(values.output)
  const plan = read(values.plan)
  verifyPlan(plan)
  if (
    execFileSync('git', ['rev-parse', 'HEAD'], { cwd: checkout, encoding: 'utf8' }).trim() !==
    plan.baseline
  )
    throw new Error('基线 checkout 与计划版本不匹配')

  // 由目标版本自己的 Registry 和 Runner 发现、执行并采集。
  const { definitions } = await import(
    pathToFileURL(join(checkout, 'scripts/scenarios/registry.mjs')).href
  )
  const native = definitions().sql
  const { executionPlan, unavailableCases } = baselineSqlPlan(plan, native)
  mkdirSync(output, { recursive: false })
  const planPath = join(output, 'execution-plan.json')
  write(planPath, executionPlan)
  console.log('目标版本未登记的 SQL case：', unavailableCases)
  const rawDir = join(output, 'execution')
  const run = spawnSync(
    process.execPath,
    [
      join(checkout, 'scripts/scenarios/run.mjs'),
      '--check',
      'sql',
      '--plan',
      planPath,
      '--side',
      'baseline',
      '--output',
      rawDir,
    ],
    { cwd: checkout, stdio: 'inherit', env: process.env },
  )
  if (run.error) throw run.error
  const rawPath = join(rawDir, 'sql/report.json')
  const raw = read(rawPath)
  copyFileSync(rawPath, join(output, 'execution-report.json'))
  const report = reconcileBaselineSql(plan, native, raw, {
    workflow: process.env.GITHUB_WORKFLOW ?? 'local',
    run: process.env.GITHUB_RUN_ID ?? 'local',
    attempt: process.env.GITHUB_RUN_ATTEMPT ?? '1',
    job: process.env.GITHUB_JOB ?? 'sql',
  })
  if (run.status !== raw.status && (run.status === 0 || raw.status === 0))
    throw new Error('基线退出状态与采集报告不匹配')
  mkdirSync(join(output, 'sql'))
  write(join(output, 'sql/report.json'), report)
  if (run.status !== 0 || report.status !== 0) process.exitCode = 1
}
