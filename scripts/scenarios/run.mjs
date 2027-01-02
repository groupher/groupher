import { execFileSync, spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { performance } from 'node:perf_hooks'
import { parseArgs } from 'node:util'

import {
  argumentsForPlan,
  assertCleanWorkspace,
  createPlan,
  digest,
  workingRevision,
} from './select.mjs'
import { runSystem, writeSystemReports } from './system.mjs'
import { cli, root } from './validate.mjs'

const json = (path) => JSON.parse(readFileSync(path, 'utf8'))
const writeJson = (path, value) => writeFileSync(path, JSON.stringify(value, null, 2) + '\n')

function runIdentity() {
  return {
    workflow: process.env.GITHUB_WORKFLOW ?? 'local',
    run: process.env.GITHUB_RUN_ID ?? 'local',
    attempt: process.env.GITHUB_RUN_ATTEMPT ?? '1',
  }
}

function verifyPlan({ id, ...payload }) {
  if (payload.version !== 1 || digest(payload) !== id) throw new Error('计划摘要不匹配')
}

function execute(command, args, { cwd = root, env = {} } = {}) {
  const result = spawnSync(command, args, {
    cwd,
    stdio: 'inherit',
    env: { ...process.env, ...env },
  })
  if (result.error) throw result.error
  if (result.status !== 0) process.exitCode = 1
  return result.status ?? 1
}

function browser(plan, out, full, list, workers) {
  const selected = { ...plan.selected.e2e, ...plan.selected.ssr }
  if (!full && !Object.keys(selected).length) return { status: 0, samples: [] }
  const args = [cli, 'test', '-c', 'frontend/e2e/playwright.scenarios.config.ts']
  if (workers) args.push('--workers', workers)
  if (!full) {
    const path = join(out, 'test-list.txt')
    writeFileSync(
      path,
      Object.values(selected)
        .map(({ selection }) => selection)
        .join('\n') + '\n',
    )
    args.push('--test-list', path)
  }
  if (list) {
    const status = execute(process.execPath, [...args, '--list'])
    return { status, samples: [] }
  }
  const file = join(out, 'attempts.json')
  const status = execute(process.execPath, args, {
    env: { SCENARIO_E2E_REPORT: file, SCENARIO_PLAN_ID: plan.id },
  })
  const report = existsSync(file) ? json(file) : null
  if (report && report.plan !== plan.id) throw new Error('Playwright 产物与计划不匹配')
  return { status, samples: report?.attempts ?? [], workers: report?.workers }
}

function exportDocuments(output) {
  if (process.versions.bun) {
    return execute(process.execPath, [join(root, 'scripts/scenarios/graphql.mjs'), output])
  }
  return execute('pnpm', [
    '--filter',
    '@groupher/local-dev-hub',
    'exec',
    'tsx',
    '../../scripts/scenarios/graphql.mjs',
    output,
  ])
}

function sql(plan, out) {
  const keys = Object.keys(plan.selected.sql ?? {})
  if (!keys.length) return { status: 0, samples: [] }
  const docs = join(out, 'graphql')
  const file = join(out, 'sql.ndjson')
  const generated = exportDocuments(docs)
  if (generated) return { status: generated, samples: [] }
  const sourceFiles = [...new Set(keys.map((key) => plan.selected.sql[key].source))]
  const status = execute(
    'mix',
    [
      'test',
      ...sourceFiles.map((source) => resolve(root, source)),
      '--max-cases',
      '1',
      '--seed',
      '0',
      ...keys.flatMap((key, i) => [i === 0 ? '--only' : '--include', `scenario_case:${key}`]),
    ],
    {
      cwd: join(root, 'backend/api'),
      env: { MIX_ENV: 'test', SCENARIO_GRAPHQL_DIR: docs, SCENARIO_SQL_REPORT: file },
    },
  )
  const samples = existsSync(file)
    ? readFileSync(file, 'utf8')
        .trim()
        .split('\n')
        .filter(Boolean)
        .map((line) => {
          const sample = JSON.parse(line)
          const source = plan.selected.sql[sample.key]?.source
          if (!source || !existsSync(join(root, source)))
            throw new Error(`未知 SQL 样本 ${sample.key}`)
          return { ...sample, caseDefinition: digest(readFileSync(join(root, source))) }
        })
    : []
  return { status, samples }
}

function bundle(plan, out, side) {
  const keys = Object.keys(plan.selected.bundle ?? {})
  if (!keys.length) return { status: 0, samples: [] }
  const definitions = json(join(root, 'scripts/scenarios/bundle/targets.json'))
  const apps = new Map()
  for (const key of keys) {
    const target = definitions[key]
    if (!target && side === 'baseline') continue
    if (!['community', 'workspace', 'landing'].includes(target?.app))
      throw new Error(`未知 Bundle 目标 ${key}`)
    const appKeys = apps.get(target.app) ?? []
    appKeys.push(key)
    apps.set(target.app, appKeys)
  }

  const samples = []
  let status = 0
  // Keep the measurement codec fixed to Bun, independent of the orchestration runtime.
  const script = join(root, 'scripts/scenarios/bundle/measure.mjs')
  const compressorRuntime = process.versions.bun ? process.execPath : 'bun'
  for (const [app, appKeys] of apps) {
    const graph = join(out, 'bundle-graph', app)
    const result = execute('pnpm', ['run', `build:prod:${app}`], {
      env: { NODE_ENV: 'production', SCENARIO_BUNDLE_GRAPH: graph },
    })
    if (result) {
      status ||= result
      continue
    }

    for (const key of appKeys) {
      try {
        samples.push(
          JSON.parse(
            execFileSync(compressorRuntime, [script, key, graph], {
              cwd: root,
              encoding: 'utf8',
              maxBuffer: 32 * 1024 * 1024,
            }),
          ),
        )
      } catch (error) {
        console.error(error)
        status = 1
        process.exitCode = 1
      }
    }
  }
  return { status, samples }
}

function load(plan, out, side) {
  const keys = Object.keys(plan.selected.load ?? {})
  if (!keys.length) return { status: 0, samples: [] }
  const docs = join(out, 'graphql')
  const exportStatus = exportDocuments(docs)
  if (exportStatus) return { status: exportStatus, samples: [] }
  const path = join(out, 'windows.json')
  const status = execute(
    process.execPath,
    [join(root, 'scripts/scenarios/load.mjs'), path, plan.id, side, ...keys],
    { env: { SCENARIO_GRAPHQL_DIR: docs } },
  )
  return { status, samples: existsSync(path) ? json(path) : [] }
}

const runners = { e2e: browser, sql, bundle, load, system: runSystem }

if (import.meta.main) {
  const { values, positionals } = parseArgs({
    options: {
      ...argumentsForPlan,
      plan: { type: 'string' },
      side: { type: 'string', default: 'candidate' },
      output: { type: 'string' },
      'full-e2e': { type: 'boolean' },
      'e2e-workers': { type: 'string' },
      list: { type: 'boolean' },
    },
    allowPositionals: true,
  })
  const plan = values.plan
    ? json(values.plan)
    : createPlan({
        ...values,
        ids: positionals,
        checks: values.check,
        files: values.file,
        full: values.full || (positionals.length === 0 && values.file.length === 0),
      })
  await runPlan(plan, values)
}

/** 默认保留已有执行器，只有选中 System 键时才追加系统检查。 */
export function enabledChecks(plan, values) {
  return Object.keys(runners).filter((check) => {
    if (values.list && check !== 'e2e') return false
    if (values.check.length)
      return values.check.includes(check) || (check === 'e2e' && values.check.includes('ssr'))
    if (check === 'system') return values.side === 'candidate' && !!plan.selected.system
    return true
  })
}

/** 核验工作区并执行固定计划，返回本次产物目录。 */
export async function runPlan(plan, values, systemUnits) {
  if (values['e2e-workers'] && !['1', '2'].includes(values['e2e-workers']))
    throw new Error('--e2e-workers 仅支持 1 或 2')
  verifyPlan(plan)
  if (!['baseline', 'candidate'].includes(values.side)) throw new Error('未知测量端')
  const commit = plan[values.side]
  const head = spawnSync('git', ['rev-parse', 'HEAD'], {
    cwd: root,
    encoding: 'utf8',
  }).stdout.trim()
  if (head !== commit) throw new Error('执行 checkout 与计划版本不匹配')
  const verifyWorkspace = () => {
    if (values.side === 'baseline' || plan.revision === head) {
      assertCleanWorkspace()
    } else if (plan.revision !== workingRevision()) {
      throw new Error('当前未提交内容与计划不匹配')
    }
  }
  verifyWorkspace()
  if (values.check.includes('system') && values.side !== 'candidate')
    throw new Error('System 仅支持候选版本')
  const output = resolve(
    values.output ??
      join(root, '.playwright/scenarios/runs', plan.id.slice(0, 12) + '-' + Date.now()),
  )
  mkdirSync(dirname(output), { recursive: true })
  mkdirSync(output, { recursive: false })
  writeJson(join(output, 'plan.json'), plan)

  for (const check of enabledChecks(plan, values)) {
    const run = runners[check]
    const directory = join(output, check)
    mkdirSync(directory)
    const start = performance.now()
    let result
    try {
      if (check === 'system')
        result = await run(plan, directory, systemUnits, undefined, values.control)
      else if (['bundle', 'load'].includes(check)) result = run(plan, directory, values.side)
      else result = run(plan, directory, values['full-e2e'], values.list, values['e2e-workers'])
      verifyWorkspace()
    } catch (error) {
      console.error(error)
      result = { status: 1, samples: [], reason: error.message }
      if (check === 'system') {
        result.reason = 'System 执行或校验失败'
        result.shards = Object.keys(plan.selected.system ?? {}).map((shard) => ({
          shard,
          status: 1,
          samples: [],
        }))
      }
      process.exitCode = 1
    }

    const inputs = (paths) => digest(paths.map((path) => digest(readFileSync(join(root, path)))))
    const measurementPaths = {
      sql: [
        'backend/api/lib/support/performance/sql_capture.ex',
        'backend/api/test/performance/support/sql_case.exs',
        'scripts/scenarios/graphql.mjs',
      ],
      bundle: ['scripts/scenarios/bundle/measure.mjs', 'scripts/scenarios/bundle/observe.mts'],
      load: [
        'scripts/scenarios/load.mjs',
        'scripts/scenarios/load-targets.json',
        'scripts/scenarios/graphql.mjs',
        'frontend/e2e/playwright.load.config.ts',
        'frontend/e2e/load/post.load.spec.ts',
        'frontend/e2e/fixtures/seed.ts',
        'local/dev-hub/src/server/seed/ci.ts',
      ],
    }
    const measurement = measurementPaths[check] ? inputs(measurementPaths[check]) : null
    const toolchain = {
      runtime: process.versions.bun ? 'bun' : 'node',
      version: process.versions.bun ?? process.versions.node,
      platform: process.platform,
      arch: process.arch,
    }
    if (['sql', 'load'].includes(check)) {
      const version = spawnSync('elixir', ['--version'], { encoding: 'utf8' })
      if (version.status !== 0) throw new Error('无法确认 Elixir/OTP 版本')
      toolchain.beam = version.stdout
        .trim()
        .split('\n')
        .map((line) => line.replace(/ \[smp:[^\]]+\]/, ''))
        .join('\n')
      toolchain.databaseProfile =
        check === 'load'
          ? 'postgres-docker-ci'
          : (process.env.SCENARIO_SQL_DB_PROFILE ?? 'managed-local-test')
    }
    const report = {
      version: 1,
      plan: plan.id,
      commit,
      revision: values.side === 'candidate' ? plan.revision : commit,
      side: values.side,
      ...(check === 'load' ? { round: process.env.SCENARIO_LOAD_ROUND ?? '1' } : {}),
      check,
      ...runIdentity(),
      job: process.env.GITHUB_JOB ?? check,
      toolchain,
      lockfile: inputs(
        check === 'sql' ? ['pnpm-lock.yaml', 'backend/api/mix.lock'] : ['pnpm-lock.yaml'],
      ),
      measurement,
      mode: check === 'e2e' && values['full-e2e'] ? 'full' : 'selected',
      ...(check === 'e2e' ? { workers: result.workers } : {}),
      durationMs: Math.round(performance.now() - start),
      status: result.status,
      reason: result.reason,
      samples: result.samples,
      artifact: digest(result.samples),
    }
    if (check === 'system') {
      if (!values.control && (result.status || plan.systemGaps?.length || !result.shards?.length))
        process.exitCode = 1
      writeSystemReports(directory, report, result.shards ?? [])
      continue
    }
    writeJson(join(directory, 'report.json'), report)
  }
  console.log(output)
  return output
}
