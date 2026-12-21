import { scalingComparable, same } from './gate.mjs'

/** 对同一候选执行中的两个规模窗口计算指纹增长。 */
export function detectNPlusOne(report, key, from, to, expectedBatches = []) {
  const result = { key, records: [from.size, to.size] }
  const samples = [from, to].map(
    (dimensions) =>
      report?.samples?.filter(
        (sample) => sample.key === key && same(sample.dimensions, dimensions),
      ) ?? [],
  )
  if (report?.status) return { ...result, classification: 'execution-failed' }
  if (samples.some((matches) => matches.length !== 1))
    return { ...result, classification: 'missing' }
  const [[small], [large]] = samples
  if ([small, large].some((sample) => sample.status === 'execution-failed'))
    return { ...result, classification: 'execution-failed' }
  if ([small, large].some((sample) => sample.status !== 'collected'))
    return { ...result, classification: 'collection-failed' }
  if (!scalingComparable(small, large, report)) return { ...result, classification: 'incomparable' }
  const valid = (sample) => {
    const rows = sample.repeatedQueries
    if (
      !Array.isArray(rows) ||
      !rows.length ||
      rows.some(
        (row) =>
          typeof row.fingerprint !== 'string' ||
          !['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'WITH'].includes(row.verb) ||
          !Number.isInteger(row.count) ||
          row.count <= 0 ||
          (row.distinctBindings !== null &&
            (!Number.isInteger(row.distinctBindings) ||
              row.distinctBindings < 0 ||
              row.distinctBindings > row.count)),
      )
    )
      return false
    return (
      new Set(rows.map((row) => JSON.stringify([row.source, row.verb, row.fingerprint]))).size ===
        rows.length &&
      rows.reduce((sum, row) => sum + row.count, 0) === sample.metrics['sql-count'] &&
      rows.filter((row) => row.verb === 'SELECT').reduce((sum, row) => sum + row.count, 0) ===
        sample.metrics['select-count']
    )
  }
  if ([small, large].some((sample) => !valid(sample)))
    return { ...result, classification: 'collection-failed' }

  const byFingerprint = (sample) =>
    new Map(
      sample.repeatedQueries.map((row) => [
        JSON.stringify([row.source, row.verb, row.fingerprint]),
        row,
      ]),
    )
  const before = byFingerprint(small)
  const after = byFingerprint(large)
  const growth = to.size - from.size
  const fingerprints = [...new Set([...before.keys(), ...after.keys()])]
    .map((id) => {
      const a = before.get(id)
      const b = after.get(id)
      const { source, verb, fingerprint } = b ?? a
      const counts = [a?.count ?? 0, b?.count ?? 0]
      const bindings = [a ? a.distinctBindings : 0, b ? b.distinctBindings : 0]
      const delta = counts[1] - counts[0]
      let classification = 'bounded'
      if (delta === 0 && counts[1] > 1) classification = 'repeated'
      if (delta > 0 && counts[1] > 1) {
        classification = 'growth-review'
        if (delta >= growth && verb === 'SELECT') {
          classification =
            bindings.every(Number.isInteger) && bindings[1] - bindings[0] >= growth
              ? 'high-confidence-n-plus-one'
              : 'suspected-n-plus-one'
        }
      }
      const batch = expectedBatches.find(
        (rule) =>
          rule.fingerprint === fingerprint &&
          rule.source === source &&
          rule.verb === verb &&
          Number.isInteger(rule.batchSize) &&
          rule.batchSize > 1 &&
          rule.reason &&
          Number.isInteger(rule.fixedExecutions) &&
          rule.fixedExecutions >= 0,
      )
      if (
        batch &&
        delta > 0 &&
        counts.every(
          (count, i) =>
            count === batch.fixedExecutions + Math.ceil([from.size, to.size][i] / batch.batchSize),
        )
      )
        classification = 'expected-batch'
      return {
        source,
        verb,
        fingerprint,
        counts,
        bindings,
        delta,
        classification,
        ...(classification === 'expected-batch' ? { batch } : {}),
        ...(delta > 0 && counts[1] > 1 && verb === 'WITH'
          ? { note: 'WITH 未确认读写类型，需复核查询增长' }
          : {}),
      }
    })
    .sort((a, b) => b.delta - a.delta)
  const groups = new Map()
  for (const row of fingerprints) {
    const key = JSON.stringify([row.source, row.verb])
    const group = groups.get(key) ?? {
      source: row.source,
      verb: row.verb,
      counts: [0, 0],
      delta: 0,
      increases: 0,
      decreases: 0,
      fixedRepeated: 0,
    }
    group.counts[0] += row.counts[0]
    group.counts[1] += row.counts[1]
    group.delta += row.delta
    group.increases += Math.max(row.delta, 0)
    group.decreases += Math.max(-row.delta, 0)
    if (row.classification === 'repeated') group.fixedRepeated++
    groups.set(key, group)
  }
  const sources = [...groups.values()].map((group) => ({
    ...group,
    possibleShapeChange: group.increases > 0 && group.decreases > 0,
  }))
  // 多个单次指纹也可能共同增加 SQL，先扣除已声明且实际匹配的批处理增量。
  const sql = [small.metrics['sql-count'], large.metrics['sql-count']]
  const expectedGrowth = fingerprints
    .filter((row) => row.classification === 'expected-batch')
    .reduce((sum, row) => sum + row.delta, 0)
  const unexplainedGrowth = sql[1] - sql[0] - expectedGrowth
  const classifications = [
    'high-confidence-n-plus-one',
    'suspected-n-plus-one',
    'growth-review',
    'repeated',
    'expected-batch',
    'bounded',
  ]
  return {
    ...result,
    operation: small.operation,
    identity: small.dimensions.identity,
    sql,
    selects: [small.metrics['select-count'], large.metrics['select-count']],
    classification:
      classifications.find(
        (status) =>
          (status === 'growth-review' && unexplainedGrowth > 0) ||
          fingerprints.some((row) => row.classification === status),
      ) ?? 'bounded',
    sources,
    fingerprints,
  }
}
