import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { appendFileSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { performance } from 'node:perf_hooks'

const digest = (value) => createHash('sha256').update(JSON.stringify(value)).digest('hex')
const read = (file) => JSON.parse(readFileSync(file, 'utf8'))
const write = (file, value) => writeFileSync(file, JSON.stringify(value, null, 2) + '\n')
const canonical = (value) =>
  Array.isArray(value)
    ? value.map(canonical)
    : value && typeof value === 'object'
      ? Object.fromEntries(
          Object.entries(value)
            .sort(([a], [b]) => a.localeCompare(b))
            .map(([k, v]) => [k, canonical(v)]),
        )
      : value
const same = (a, b) => JSON.stringify(canonical(a)) === JSON.stringify(canonical(b))
const sampleId = (sample) => digest([sample.key, canonical(sample.dimensions)])

/** 只比较确定性指标；缓存从不替代本轮实测或进入正式汇总器。 */
export function deterministicSample(sample) {
  return {
    key: sample.key,
    dimensions: sample.dimensions,
    status: sample.status,
    caseDefinition: sample.caseDefinition,
    document: sample.document,
    operation: sample.operation,
    fields: sample.fields,
    variables: sample.variables,
    comparison: sample.comparison,
    metrics: Object.fromEntries(
      Object.entries(sample.metrics ?? {}).filter(
        ([key]) =>
          /(?:count|rows)$/.test(key) || key === 'transactions' || key === 'author-query-growth',
      ),
    ),
    repeatedQueries: sample.repeatedQueries?.map(({ queryUs: _queryUs, ...query }) => query),
  }
}

/** 只有原生 SQL 测试文件的局部修改可以缩小预测；任何未知路径均全选。 */
export function incrementalSqlKeys(plan) {
  const units = plan.selected.sql ?? {}
  const keys = Object.keys(units)
  const files = plan.files ?? []
  const known =
    files.length > 0 &&
    files.every(
      (file) =>
        file.startsWith('backend/api/test/performance/') &&
        file.endsWith('_test.exs') &&
        Object.values(units).some((unit) => unit.source === file),
    )
  return {
    keys: known ? keys.filter((key) => files.includes(units[key].source)) : keys,
    reason: known ? 'native-test-source-only' : 'unknown-impact-full-selection',
  }
}

/** 缓存仅发布候选版本的摘要，不存变量、文档或原始 SQL。 */
export function sqlCacheProjection(candidate) {
  return {
    version: 2,
    context: {
      commit: candidate.commit,
      side: candidate.side,
      sourceValid:
        candidate.version === 1 &&
        candidate.check === 'sql' &&
        candidate.status === 0 &&
        candidate.revision === candidate.commit &&
        candidate.artifact === digest(candidate.samples),
      profile: process.env.SCENARIO_SQL_DB_PROFILE ?? 'local',
      measurement: candidate.measurement,
      toolchain: candidate.toolchain,
      lockfile: candidate.lockfile,
    },
    samples: candidate.samples.map((sample) => ({
      id: sampleId(sample),
      digest: digest(canonical(deterministicSample(sample))),
    })),
  }
}

/** 核对本轮完整实测与历史摘要，输出不参与门禁的确定性混淆矩阵和阶段计时。 */
export function sqlShadow(plan, fresh, candidate, cached, timings = []) {
  const complete = (report, side) =>
    report?.version === 1 &&
    report.check === 'sql' &&
    report.side === side &&
    report.commit === plan[side] &&
    report.revision === plan[side] &&
    report.status === 0 &&
    Array.isArray(report.samples) &&
    report.artifact === digest(report.samples) &&
    report.samples.length ===
      Object.values(plan.selected.sql ?? {}).reduce(
        (total, unit) => total + unit.expectedSamples.length,
        0,
      ) &&
    report.samples.every(
      (sample) =>
        sample &&
        Object.hasOwn(plan.selected.sql ?? {}, sample.key) &&
        plan.selected.sql[sample.key].expectedSamples.some((dimensions) =>
          same(dimensions, sample.dimensions),
        ),
    ) &&
    Object.entries(plan.selected.sql ?? {}).every(([key, unit]) =>
      unit.expectedSamples.every(
        (dimensions) =>
          report.samples.filter(
            (sample) =>
              sample.key === key &&
              same(sample.dimensions, dimensions) &&
              sample.status === 'collected',
          ).length === 1,
      ),
    )
  const baselineValid = fresh?.plan === plan.id && complete(fresh, 'baseline')
  const candidateValid = candidate?.plan === plan.id && complete(candidate, 'candidate')
  const cacheValid =
    baselineValid &&
    cached?.version === 2 &&
    cached.context?.commit === plan.baseline &&
    cached.context?.side === 'candidate' &&
    cached.context?.sourceValid === true &&
    cached.context?.profile === (process.env.SCENARIO_SQL_DB_PROFILE ?? 'local') &&
    same(cached.context?.measurement, fresh.measurement) &&
    same(cached.context?.toolchain, fresh.toolchain) &&
    same(cached.context?.lockfile, fresh.lockfile) &&
    Array.isArray(cached.samples) &&
    cached.samples.length === fresh.samples.length &&
    fresh.samples.every(
      (sample) =>
        cached.samples.filter((previous) => previous.id === sampleId(sample)).length === 1,
    )
  const rows =
    baselineValid && candidateValid
      ? fresh.samples.map((baseline) => {
          const current = candidate.samples.find(
            (sample) => sampleId(sample) === sampleId(baseline),
          )
          const previous =
            cacheValid && cached.samples.find((sample) => sample.id === sampleId(baseline))
          const comparable =
            same(fresh.measurement, candidate.measurement) &&
            same(fresh.toolchain, candidate.toolchain) &&
            same(baseline.caseDefinition, current.caseDefinition) &&
            same(baseline.variables, current.variables) &&
            same(baseline.comparison, current.comparison)
          const observedChange = comparable
            ? !same(deterministicSample(baseline), deterministicSample(current))
            : null
          return {
            key: baseline.key,
            dimensions: baseline.dimensions,
            observedChange,
            cache: previous
              ? previous.digest === digest(canonical(deterministicSample(baseline)))
                ? 'fresh-validated'
                : 'drift'
              : 'unavailable',
          }
        })
      : []
  const incremental = incrementalSqlKeys(plan)
  const omitted = rows.filter((row) => !incremental.keys.includes(row.key))
  return {
    version: 1,
    mode: 'shadow-only',
    baseline: plan.baseline,
    candidate: plan.candidate,
    baselineValid,
    candidateValid,
    cacheValid: Boolean(cacheValid),
    cacheTrust: 'observation-only-never-authoritative',
    timingComparableAcrossRuns: false,
    timings,
    incremental: {
      ...incremental,
      selected: Object.keys(plan.selected.sql ?? {}).length,
      label: 'deterministic-output-change-not-business-impact',
      omittedSamples: omitted.length,
      incomparableSamples: rows.filter((row) => row.observedChange === null).length,
      confusion:
        baselineValid && candidateValid
          ? {
              truePositive: rows.filter(
                (row) => incremental.keys.includes(row.key) && row.observedChange === true,
              ).length,
              falsePositive: rows.filter(
                (row) => incremental.keys.includes(row.key) && row.observedChange === false,
              ).length,
              falseNegative: omitted.filter((row) => row.observedChange === true).length,
              trueNegative: omitted.filter((row) => row.observedChange === false).length,
            }
          : null,
    },
    cache: {
      availableSamples: rows.filter((row) => row.cache !== 'unavailable').length,
      driftSamples: rows.filter((row) => row.cache === 'drift').length,
      savedSeconds: 0,
      potentialSavedSeconds: null,
      reason: 'deterministic-reuse-only-timing-still-requires-fresh-measurement',
    },
    rows,
  }
}

if (import.meta.main) {
  const [mode, ...args] = process.argv.slice(2)
  if (mode === 'phase') {
    const [receipt, name, cwd, command, ...commandArgs] = args
    mkdirSync(dirname(resolve(receipt)), { recursive: true })
    const started = new Date().toISOString()
    const start = performance.now()
    const result = spawnSync(command, commandArgs, {
      cwd: resolve(cwd),
      stdio: 'inherit',
      env: process.env,
    })
    appendFileSync(
      receipt,
      JSON.stringify({
        name,
        started,
        ended: new Date().toISOString(),
        elapsedMs: performance.now() - start,
        status: result.status ?? 1,
        signal: result.signal,
      }) + '\n',
    )
    if (result.error) console.error(result.error.message)
    process.exitCode = result.status ?? 1
  } else if (mode === 'key') {
    const plan = read(args[0])
    const side = args[1]
    if (!['baseline', 'candidate'].includes(side) || !/^[a-f0-9]{40}$/.test(plan[side]))
      throw new Error('无效 SQL cache 版本')
    const selected = Object.fromEntries(
      Object.entries(plan.selected.sql ?? {})
        .sort(([a], [b]) => a.localeCompare(b))
        .map(([key, { source, expectedSamples }]) => [key, { source, expectedSamples }]),
    )
    console.log(
      digest({
        commit: plan[side],
        selected: canonical(selected),
        profile: process.env.SCENARIO_SQL_DB_PROFILE,
        environment: 'ubuntu-otp29.1.3-elixir1.20.5-v1',
      }),
    )
  } else if (mode === 'shadow') {
    const [planFile, baselineFile, candidateFile, cacheFile, timingFile, output] = args
    const plan = read(planFile)
    const optional = (file) => (existsSync(file) ? read(file) : null)
    const fresh = optional(baselineFile)
    const candidate = optional(candidateFile)
    const report = sqlShadow(
      plan,
      fresh,
      candidate,
      optional(cacheFile),
      existsSync(timingFile)
        ? readFileSync(timingFile, 'utf8').trim().split('\n').filter(Boolean).map(JSON.parse)
        : [],
    )
    write(output, report)
    if (report.candidateValid) write(cacheFile + '.publish', sqlCacheProjection(candidate))
    console.log(JSON.stringify(report, null, 2))
  } else throw new Error('用法：sql-ci.mjs phase|key|shadow')
}
