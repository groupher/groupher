import { execFileSync } from 'node:child_process'
import { readdirSync, readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

export const root = fileURLToPath(new URL('../../', import.meta.url))
export const cli = createRequire(import.meta.url).resolve('@playwright/test/cli')
export const nodeRuntime = process.versions.bun ? 'node' : process.execPath

function collect(suites, parents = []) {
  return suites.flatMap((suite) => [
    ...suite.specs.flatMap((spec) =>
      spec.tests.map((test) => ({
        selection: `[${test.projectName}] › ${spec.file} › ${[...parents, spec.title].join(' › ')}`,
        source: `${spec.file}:${spec.line}`,
        title: spec.title,
        keys: test.annotations.filter((a) => a.type === 'e2e-key').map((a) => a.description),
        steps: test.annotations.filter((a) => a.type === 'scenario-step').map((a) => a.description),
      })),
    ),
    ...collect(
      suite.suites ?? [],
      suite.file === suite.title ? parents : [...parents, suite.title],
    ),
  ])
}

/** 读取 Playwright 原生发现结果及静态执行键，不启动服务或执行浏览器用例。 */
export function discover(config = 'frontend/e2e/playwright.scenarios.config.ts') {
  const env = { ...process.env }
  delete env.PLAYWRIGHT_JSON_OUTPUT_FILE
  delete env.PLAYWRIGHT_JSON_OUTPUT_NAME
  const output = execFileSync(
    nodeRuntime,
    [cli, 'test', '-c', config, '--list', '--reporter=json'],
    {
      cwd: root,
      env,
      encoding: 'utf8',
      maxBuffer: 32 * 1024 * 1024,
    },
  )
  return collect(JSON.parse(output).suites)
}

/** 读取 JSON 场景数组并保留所属领域文件。 */
export function readRegistry(dir = join(root, 'scenarios/registry')) {
  return readdirSync(dir)
    .filter((name) => name.endsWith('.json'))
    .sort()
    .flatMap((name) => {
      const entries = JSON.parse(readFileSync(join(dir, name), 'utf8'))
      if (!Array.isArray(entries)) throw new Error(`${name} 应为场景数组`)
      return entries.map((entry) => ({ ...entry, registry: name }))
    })
}

const valid = (key) => typeof key === 'string' && key.length > 0 && !/\s/.test(key)

/** 按执行键关联场景，返回含源位置的盘点行及全部引用错误。 */
export function inventory(tests, entries) {
  const errors = []
  const definitions = new Map()
  const owners = new Map()
  const ids = new Set()
  if (!tests.length) errors.push('未发现全栈 E2E 用例')
  for (const { keys, source } of tests) {
    const [key] = keys
    if (keys.length !== 1 || !valid(key)) {
      errors.push(`${source} 必须有且仅有一个有效的 e2e-key`)
      continue
    }
    if (definitions.has(key)) errors.push(`重复执行键 ${key}（${definitions.get(key)}、${source}）`)
    definitions.set(key, source)
  }
  for (const entry of entries) {
    const id = entry?.id
    const refs = entry?.checks?.e2e?.tests ?? []
    if (
      !valid(id) ||
      !Array.isArray(refs) ||
      (!refs.length && !Object.keys(entry?.checks ?? {}).some((check) => check !== 'e2e'))
    ) {
      errors.push(`无效场景或缺少 E2E 引用 ${JSON.stringify(entry)}`)
      continue
    }
    if (ids.has(id)) errors.push(`重复业务 ID ${id}`)
    ids.add(id)
    for (const key of refs) {
      if (!definitions.has(key)) errors.push(`${id} 悬空引用 ${key}`)
      if (!owners.has(key)) owners.set(key, new Set())
      const bindings = owners.get(key)
      if (bindings.has(id)) errors.push(`${id} 重复引用 ${key}`)
      bindings.add(id)
    }
  }
  const rows = tests.map(({ source, title, keys, selection, steps = [] }) => {
    const key = keys[0]
    const scenarios = [...(owners.get(key) ?? [])]
    if (!scenarios.length) errors.push(`${source} 未登记用例 ${key ?? title}`)
    return { source, title, key, scenarios, selection, ...(steps.length ? { steps } : {}) }
  })
  return { rows, errors }
}
