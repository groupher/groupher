import { readdirSync, readFileSync } from 'node:fs'
import { join, relative } from 'node:path'

import { bindSystem, discoverSystem } from './system.mjs'
import { inventory, root } from './validate.mjs'

export const refFields = {
  system: 'tests',
  e2e: 'tests',
  ssr: 'cases',
  sql: 'cases',
  bundle: 'targets',
  load: 'cases',
}
/** 生成执行器使用的唯一引用。SQL case 以业务 ID 限定作用域。 */
export const keyFor = (check, scenario, key) => (check === 'sql' ? scenario + '/' + key : key)

/** 发现原生 SQL case 和已定义的 Bundle、Load 目标。 */
export function definitions() {
  const targetsPath = 'scripts/scenarios/bundle/targets.json'
  const targets = Object.entries(JSON.parse(readFileSync(join(root, targetsPath), 'utf8')))
  const samples = JSON.parse(readFileSync(join(root, 'scenarios/sql-samples.json'), 'utf8'))
  const sql = new Map()
  const directory = join(root, 'backend/api/test/performance')
  for (const entry of readdirSync(directory, { recursive: true }).filter((file) =>
    file.endsWith('_test.exs'),
  )) {
    const file = join(directory, entry)
    const source = relative(root, file)
    for (const [, scheduled, key] of readFileSync(file, 'utf8').matchAll(
      /^[ \t]*(@tag :nightly_performance\r?\n[ \t]*)?@tag scenario_case: "([^"]+)"[ \t]*$/gm,
    )) {
      if (sql.has(key)) throw new Error(`重复 SQL case ${key}`)
      const expectedSamples = samples[key]
      if (
        !Array.isArray(expectedSamples) ||
        !expectedSamples.length ||
        expectedSamples.some(
          (sample) =>
            !sample ||
            typeof sample !== 'object' ||
            Array.isArray(sample) ||
            !Object.keys(sample).length ||
            Object.values(sample).some(
              (value) => !['string', 'number', 'boolean'].includes(typeof value),
            ),
        ) ||
        new Set(expectedSamples.map((sample) => JSON.stringify(Object.entries(sample).sort())))
          .size !== expectedSamples.length
      )
        throw new Error(`SQL case ${key} 缺少唯一且有效的预期样本维度`)
      sql.set(key, { key, source, expectedSamples, ...(scheduled ? { scheduled: true } : {}) })
    }
  }
  for (const key of Object.keys(samples)) {
    if (!sql.has(key)) throw new Error(`未定义 SQL case ${key} 的样本维度`)
  }
  const loadPath = 'scripts/scenarios/load-targets.json'
  const load = Object.keys(JSON.parse(readFileSync(join(root, loadPath), 'utf8')))
  return {
    system: discoverSystem(),
    sql,
    bundle: new Map(
      targets.map(([key, { app, route, locale, phase, identity }]) => [
        key,
        { key, source: targetsPath, app, expectedSamples: [{ route, locale, phase, identity }] },
      ]),
    ),
    load: new Map(load.map((key) => [key, loadPath])),
  }
}

/** 校验不同执行器的原生定义及 Registry 双向引用。 */
export function registryInventory(
  tests,
  entries,
  native = definitions(),
  browserSteps = JSON.parse(readFileSync(join(root, 'scenarios/browser-steps.json'), 'utf8')),
) {
  const { rows, errors } = inventory(tests, entries)
  const browser = new Map(rows.map(({ steps, ...row }) => [row.key, row]))
  for (const [key, steps] of Object.entries(browserSteps)) {
    const unit = browser.get(key)
    if (
      !unit ||
      !Array.isArray(steps) ||
      !steps.length ||
      new Set(steps).size !== steps.length ||
      !steps.every((step) => unit.scenarios.includes(step))
    ) {
      errors.push(`必需浏览器步骤与 E2E Registry 引用不符 ${key}`)
      continue
    }
    unit.requiredSteps = steps
  }
  for (const { key, steps = [] } of rows) {
    const expected = browser.get(key)?.requiredSteps ?? []
    if (steps.length !== expected.length || !expected.every((step) => steps.includes(step)))
      errors.push(`Playwright scenario-step 注解与必需步骤清单不符 ${key}`)
  }
  for (const entry of entries) {
    const config = entry.checks?.e2e
    if (config?.runtime)
      for (const key of config.tests) {
        const unit = browser.get(key)
        if (unit) unit.runtime = config.runtime
      }
  }
  const units = {
    system: new Map(),
    e2e: browser,
    ssr: browser,
    ...Object.fromEntries(
      Object.entries(native).map(([check, files]) => [
        check,
        new Map(
          [...files].map(([key, value]) => [
            key,
            typeof value === 'string' ? { key, source: value } : value,
          ]),
        ),
      ]),
    ),
  }

  for (const { id, checks, triggers, requirements } of entries) {
    if (
      triggers !== undefined &&
      (!Array.isArray(triggers) ||
        triggers.some(
          (path) => typeof path !== 'string' || !path || /(^\/|\.{2}|\\|\*)/.test(path),
        ))
    ) {
      errors.push(`${id} 的 triggers 必须为仓库相对文件或目录`)
    }
    if (
      !checks ||
      typeof checks !== 'object' ||
      Array.isArray(checks) ||
      (!Object.keys(checks).length && !requirements?.length)
    )
      errors.push(`${id} 缺少 checks 或验收项`)
    for (const [check, config] of Object.entries(checks ?? {})) {
      const refs = config?.[refFields[check]]
      if (
        !refFields[check] ||
        !Array.isArray(refs) ||
        !refs.length ||
        new Set(refs).size !== refs.length
      ) {
        errors.push(`${id} 的 ${check} 引用无效`)
        continue
      }
      for (const ref of refs) {
        const key = keyFor(check, id, ref)
        if (!units[check].has(key)) errors.push(`${id} 悬空引用 ${check}/${key}`)
      }
    }
  }
  for (const entry of entries) {
    if (entry.requirements !== undefined || entry.checks?.system)
      bindSystem(entry, units.system, errors)
  }
  for (const unit of units.system.values()) {
    for (const step of unit.steps) {
      if (!unit.requirements?.some((item) => item.steps.includes(step)))
        errors.push(`未登记 System 步骤 ${unit.key}/${step}`)
    }
  }
  for (const check of ['sql', 'bundle', 'load', 'system']) {
    const matching = entries.flatMap(({ id, checks }) =>
      (checks?.[check]?.[refFields[check]] ?? []).map((key) => keyFor(check, id, key)),
    )
    for (const key of units[check].keys()) {
      if (!matching.includes(key)) errors.push(`未登记 ${check} 执行键 ${key}`)
    }
  }
  return { rows, errors, units }
}
