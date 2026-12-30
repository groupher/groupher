import rawFixture from './fixtures/comment-reports.json' with { type: 'json' }
import sqlSamples from '../../scenarios/sql-samples.json' with { type: 'json' }
import { createHash } from 'node:crypto'
import { digest } from './plan.mjs'
import fixture from './fixtures/comment.json' with { type: 'json' }

const safe = (value) =>
  typeof value === 'string' && /^[a-zA-Z0-9][a-zA-Z0-9_.:-]{0,127}$/.test(value)
const nonnegative = (value) => Number.isSafeInteger(value) && value >= 0
const artifact = (samples) => createHash('sha256').update(JSON.stringify(samples)).digest('hex')
const invalid = () => {
  throw new Error('原生身份或证据无效')
}

/** 从发现或执行记录提取不透明键。参数实例必须来自原生稳定标识，重复记录由调用方保留。 */
export function nativeKey(runner, row) {
  const { file, module, name, project, instance, key, dimensions } = row
  if (runner === 'compile' && safe(key)) return 'compile:' + key
  if (runner === 'system' && safe(key)) return key
  if (
    runner === 'sql' &&
    typeof key === 'string' &&
    key.split('/').every(safe) &&
    dimensions &&
    typeof dimensions === 'object' &&
    !Array.isArray(dimensions)
  ) {
    return 'sql:' + digest([key, dimensions])
  }
  if (
    !['exunit', 'vitest'].includes(runner) ||
    typeof file !== 'string' ||
    !file
      .split('/')
      .every((part) => part && !['.', '..'].includes(part) && !/[\\:\x00-\x1f]/.test(part)) ||
    typeof name !== 'string' ||
    !name.trim()
  )
    invalid()
  const owner = runner === 'exunit' ? module : project
  if (typeof owner !== 'string' || !owner.trim()) invalid()
  if (
    instance !== undefined &&
    (runner !== 'vitest' ||
      !(nonnegative(instance) || (typeof instance === 'string' && instance.trim())))
  )
    invalid()
  return runner + ':' + digest([owner, file, name, instance ?? null])
}

/** 将 Vitest JSON 文件结果展开为完整用例，保留重复实例和文件级失败。 */
export function vitestRecords(report, project) {
  return report.testResults.flatMap((file) => {
    const rows = file.assertionResults.map((row) => ({
      key: nativeKey('vitest', { file: file.name, project, name: row.fullName, instance: row.id }),
      status: row.status === 'pending' ? 'skipped' : row.status,
      retry: row.retryCount ?? 0,
      durationMs: row.duration ?? 0,
    }))
    if (file.status === 'failed' && !rows.some((row) => row.status === 'failed')) {
      rows.push({
        key: 'vitest-setup:' + digest([project, file.name]),
        status: 'failed',
        retry: 0,
        durationMs: 0,
      })
    }
    return rows
  })
}

function checkSystem(report, sample, item, context) {
  const { environment } = context
  if (!item || !safe(environment) || !Array.isArray(sample.steps)) invalid()
  const expected = new Set(item.targets.flatMap((target) => target.steps))
  if (!expected.size) invalid()
  const steps = new Map()
  for (const { step, status } of sample.steps) {
    if (!expected.has(step) || steps.has(step) || !['passed', 'failed'].includes(status)) invalid()
    steps.set(step, status)
  }
  const passed = [...steps].filter(([, status]) => status === 'passed').map(([step]) => step)
  const managed =
    report.environment === environment &&
    report.cleanup === 'cleaned' &&
    typeof report.instanceId === 'string' &&
    report.instanceId.length > 0 &&
    (!context.instanceId || context.instanceId === report.instanceId) &&
    (!context.seedRun || context.seedRun === report.seedRun) &&
    /^sys-[a-f0-9]{24}$/.test(report.seedRun)
  const valid =
    sample.status === 'passed' &&
    sample.failure === undefined &&
    passed.length === expected.size &&
    managed
  return { steps: passed, status: valid ? 'passed' : 'failed' }
}

function sqlValid(sample, unique) {
  return (
    sample.status === 'collected' &&
    nonnegative(sample.metrics?.['sql-count']) &&
    unique &&
    sample.unattributed === 0 &&
    Array.isArray(sample.errorCodes) &&
    !sample.errorCodes.length
  )
}

/** 校验原生场景分片与摘要，按生产者合同归一证据。编译、ExUnit 和 Vitest 使用已展开的用例数组。 */
export function adaptNative(producer, report, context) {
  const { check: runner, workflow, run, job, side, attempt, samples, status, blocked } = report
  const { producerId } = producer
  if (!['compile', 'exunit', 'vitest', 'system', 'sql'].includes(runner)) invalid()
  if (
    !context ||
    !safe(context.plan) ||
    typeof context.commit !== 'string' ||
    !/^(?:[a-f0-9]{40}|[a-f0-9]{64})$/.test(context.commit)
  )
    invalid()
  if (
    runner !== producer.runner ||
    !['candidate', 'baseline'].includes(side) ||
    ![workflow, run, job].every(safe) ||
    typeof attempt !== 'string' ||
    !/^[1-9]\d{0,11}$/.test(attempt) ||
    Number(attempt) < 1 ||
    !Array.isArray(samples) ||
    !nonnegative(status) ||
    !Number.isFinite(report.durationMs) ||
    report.durationMs < 0 ||
    (blocked !== undefined && typeof blocked !== 'boolean') ||
    (blocked && (!status || samples.length))
  )
    invalid()
  if (
    report.version !== 1 ||
    report.plan !== context.plan ||
    report.commit !== context.commit ||
    report.artifact !== artifact(samples) ||
    (runner === 'system' && (!safe(context.revision) || report.revision !== context.revision))
  )
    invalid()
  if (
    runner === 'system' &&
    (report.shard !== context.shard ||
      !safe(report.shard) ||
      samples.length > 1 ||
      samples.some((row) => row.key !== report.shard || !['passed', 'failed'].includes(row.status)))
  )
    invalid()
  // SQL 原生报告以检查类型和侧别定位单个产物，没有分片字段。
  const shard =
    runner === 'system'
      ? context.shardIndex
      : runner === 'sql' && report.shard === undefined
        ? 1
        : report.shard
  if (!nonnegative(shard) || !shard) invalid()
  const cleanup =
    report.cleanup === 'cleaned'
      ? 'passed'
      : report.cleanup === 'failed'
        ? 'failed'
        : producer.cleanupRequired
          ? 'pending'
          : 'none'
  const counts = new Map()
  if (runner === 'sql')
    for (const sample of samples) {
      const key = nativeKey('sql', sample)
      counts.set(key, (counts.get(key) ?? 0) + 1)
    }
  const records = samples.map((row) => {
    const key = runner === 'vitest' ? row.key : nativeKey(runner, row)
    if (
      runner === 'vitest' &&
      !(typeof key === 'string' && /^vitest(?:-setup)?:[a-f0-9]{64}$/.test(key))
    )
      invalid()
    const item = producer.items.find((entry) => entry.key === key)
    const retry = row.retry ?? 0
    const durationMs = row.durationMs ?? report.durationMs
    if (!nonnegative(retry) || !Number.isFinite(durationMs) || durationMs < 0) invalid()
    const result = { key, retry, durationMs, steps: [], sampleValid: true }
    if (runner === 'system') return { ...result, ...checkSystem(report, row, item, context) }
    if (runner === 'vitest' && key.startsWith('vitest-setup:') && row.status !== 'failed') invalid()
    if (runner === 'sql') {
      if (!['collected', 'collection-failed', 'execution-failed'].includes(row.status)) invalid()
      const sampleValid = sqlValid(row, counts.get(key) === 1)
      return { ...result, sampleValid, status: sampleValid ? 'passed' : 'failed' }
    }
    if (
      !safe(key) ||
      !['passed', 'failed', 'skipped', 'excluded', 'cancelled', 'unknown'].includes(row.status)
    )
      invalid()
    return { ...result, status: row.status }
  })
  const failedAttempts = new Set(
    records.filter((row) => row.status === 'failed').map((row) => digest([row.key, row.retry])),
  )
  for (const record of records) {
    if (record.retry > 0 && !failedAttempts.has(digest([record.key, record.retry - 1]))) invalid()
  }
  return {
    producerId,
    runner,
    shard,
    side,
    native: { workflow, run, job, attempt: Number(attempt) },
    status: blocked ? 'blocked' : 'finished',
    exitCode: blocked ? null : status,
    cleanup,
    records,
    ...(blocked ? { reason: 'native-blocked' } : {}),
    artifactDigest: digest(report),
  }
}

/** 检查评论分页四个点击窗口的唯一性与 SQL 采集结果。 */
export function commentSamples(observations) {
  return (
    Array.isArray(observations) &&
    observations.length === fixture.system.steps.length &&
    fixture.system.steps.every((step) =>
      observations.some(
        (row) =>
          row?.mode + '-' + row?.identity === step &&
          row.pageSql?.status === 'collected' &&
          nonnegative(row.pageSql.count),
      ),
    )
  )
}

/** 构造离线回放样本。SQL 维度来自登记表，浏览器窗口来自验收记录，System 分片和退出状态为模拟数据。 */
export function commentNativeFixture() {
  const { sql, system, exunit, observations } = structuredClone(fixture)
  const candidateCommit = 'b'.repeat(40)
  const context = {
    plan: 'fixture-plan',
    commit: candidateCommit,
    revision: candidateCommit,
    shard: system.key,
    shardIndex: 1,
    environment: system.environment,
    instanceId: 'fixture-instance',
    seedRun: 'sys-' + 'a'.repeat(24),
  }
  const producers = []

  const rawReports = structuredClone(rawFixture)
  function add(runner, discovered) {
    const native = { workflow: 'local', run: 'local', job: runner, attempt: 1 }
    const producer = {
      producerId: runner,
      runner,
      shard: 1,
      side: 'candidate',
      native,
      required: true,
      maxRetries: 0,
      cleanupRequired: runner === 'system',
      items: discovered.map((row) => ({
        key: nativeKey(runner, row),
        sampleRequired: runner === 'sql',
        targets:
          runner === 'system'
            ? [{ id: 'comment.page', steps: system.steps }]
            : runner === 'sql'
              ? [{ id: 'comment.page', steps: [] }]
              : [],
      })),
    }
    producers.push(producer)
  }
  add('compile', [{ key: 'backend-api' }])
  add('exunit', [exunit])
  add(
    'sql',
    sql.flatMap((key) => sqlSamples[key].map((dimensions) => ({ key, dimensions }))),
  )
  if (!commentSamples(observations)) invalid()
  add('system', [system])
  const input = {
    version: 1,
    workspaceId: 'fixture-workspace',
    mode: 'workspace',
    scope: 'targeted',
    source: 'local',
    baseCommit: 'a'.repeat(40),
    candidateCommit,
    workspaceDigest: digest('fixture-workspace'),
    policy: { profile: 'fixture', nativePlan: context.plan },
    notApplicable: [
      { runner: 'sql', reason: 'deep-pagination-scheduled-only' },
      { runner: 'e2e', reason: 'not-requested' },
      { runner: 'vitest', reason: 'separate-fixture' },
    ],
    tools: { native: 1 },
    environment: { profile: 'local', systemDigest: digest([context.instanceId, context.seedRun]) },
    sampling: {
      windows: 4,
      sql: sql.map((key) => ({ key: digest(key), dimensions: sqlSamples[key] })),
    },
    producers,
    resources: [
      { id: 'fixture-system', owner: 'system', isolation: 'exclusive', cleanupRequired: true },
    ],
  }
  return { input, rawReports, context }
}

/** 按固定发现清单核验原生样本，交给集成层绑定外层运行身份。 */
export function commentFixture() {
  const { input, rawReports, context } = commentNativeFixture()
  const reports = rawReports.map((raw, index) => adaptNative(input.producers[index], raw, context))
  return { input, reports }
}
