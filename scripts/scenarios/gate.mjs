function canonical(value) {
  if (Array.isArray(value)) return value.map(canonical)
  if (value && typeof value === 'object') {
    return Object.fromEntries(
      Object.keys(value)
        .sort()
        .map((key) => [key, canonical(value[key])]),
    )
  }
  return value
}

/** 按键排序后比较结构化样本条件，保留数组顺序。 */
export const same = (a, b) => JSON.stringify(canonical(a)) === JSON.stringify(canonical(b))
/** 将预算范围、比较类型、指标和样本维度转换为稳定标识。 */
export const budgetId = ({ check, key, comparison, metric, dimensions, from }) =>
  JSON.stringify(
    canonical({ check, key, comparison, metric, dimensions, ...(from ? { from } : {}) }),
  )

/** 比较目标分支与候选策略，并标出严格规则的降级。 */
export function policyChanges(approved, proposed, strict = false) {
  const changes = []
  const current = new Map(proposed.budgets.map((rule) => [budgetId(rule), rule]))
  for (const prior of approved.budgets) {
    const next = current.get(budgetId(prior))
    current.delete(budgetId(prior))
    if (same(prior, next)) continue
    changes.push({
      id: budgetId(prior),
      change: next ? 'changed' : 'removed',
      blocking:
        strict &&
        prior.mode === 'strict' &&
        (!next ||
          next.mode !== 'strict' ||
          next.limit > prior.limit ||
          prior.triggers.some((path) => !next.triggers.includes(path))),
    })
  }
  for (const [id] of current) changes.push({ id, change: 'added', blocking: false })
  if (!same(approved.exceptions, proposed.exceptions)) {
    changes.push({ change: 'exceptions-changed', blocking: false })
  }
  return changes
}

function exact(samples, key, dimensions, metric) {
  const matches = samples.filter(
    (sample) => sample.key === key && same(sample.dimensions, dimensions),
  )
  if (matches.length > 1) return { status: 'configuration-error' }
  if (!matches.length) return { status: 'missing' }
  const [sample] = matches
  if (['execution-failed', 'collection-failed'].includes(sample.status))
    return { status: sample.status }
  if (sample.status !== 'collected') return { status: 'configuration-error' }
  if (!Number.isFinite(sample.metrics?.[metric])) return { status: 'collection-failed' }
  return { status: 'collected', sample, value: sample.metrics[metric] }
}

/** 核对两份样本的测量器、工具链、夹具和执行条件。 */
export function comparable(base, candidate, baseline, report) {
  return (
    same(baseline.measurement, report.measurement) &&
    same(baseline.toolchain, report.toolchain) &&
    same(base.caseDefinition, candidate.caseDefinition) &&
    same(base.variables, candidate.variables) &&
    same(base.comparison, candidate.comparison)
  )
}

function hasScalingEvidence(sample) {
  const nonempty = (value) => typeof value === 'string' && value.trim().length > 0
  const fieldPath = /^(?:[_A-Za-z][_0-9A-Za-z]*\.)*(?:\.\.\.)?[_A-Za-z][_0-9A-Za-z]*$/
  return (
    [sample.operation, sample.document, sample.caseDefinition].every(nonempty) &&
    Array.isArray(sample.fields) &&
    sample.fields.length > 0 &&
    [...sample.fields].every(
      (field) => typeof field === 'string' && field.trim() === field && fieldPath.test(field),
    )
  )
}

/** 比较声明的规模变量及同组非规模输入证明，保留其余条件。 */
export function scalingComparable(small, large, report) {
  const a = small.scaling
  const b = large.scaling
  if (
    !hasScalingEvidence(small) ||
    !hasScalingEvidence(large) ||
    !a ||
    !b ||
    !small.dimensions.fixture ||
    !large.dimensions.fixture ||
    !Array.isArray(a.path) ||
    !a.path.length ||
    !same(a.path, b.path) ||
    a.path.join('.') !== small.dimensions.scalePath ||
    a.path.join('.') !== large.dimensions.scalePath ||
    !a.inputProof ||
    a.inputProof !== b.inputProof ||
    a.records !== small.dimensions.size ||
    b.records !== large.dimensions.size ||
    small.operation !== large.operation ||
    small.document !== large.document ||
    !same(small.fields, large.fields)
  )
    return false
  const { size: _smallSize, ...smallDimensions } = small.dimensions
  const { size: _largeSize, ...largeDimensions } = large.dimensions
  if (!same(smallDimensions, largeDimensions)) return false
  const masked = (sample) => {
    const variables = structuredClone(sample.variables)
    const parent = a.path.slice(0, -1).reduce((value, key) => value?.[key], variables)
    const key = a.path.at(-1)
    if (!parent || !Object.hasOwn(parent, key)) return null
    const value = parent[key]
    if (typeof value === 'object' && value?.count !== sample.dimensions.size) return null
    parent[key] = 'scale'
    return variables
  }
  const left = masked(small)
  const right = masked(large)
  return (
    left !== null &&
    right !== null &&
    comparable({ ...small, variables: left }, { ...large, variables: right }, report, report)
  )
}

function absoluteStatus(before, after, limit) {
  if (after <= limit) return 'within-budget'
  if (before <= limit) return 'new-regression'
  if (after < before) return 'improved-but-over-budget'
  if (after > before) return 'worsened-over-budget'
  return 'existing-over-budget'
}

export const within = new Set(['within-budget', 'excepted'])

/** 对精确匹配的样本应用单项预算及有效的数值例外。 */
export function evaluateBudget(rule, candidate, baseline, exceptions, date) {
  const { key, metric, comparison, dimensions, from, limit } = rule
  const id = budgetId(rule)
  const evidence = { id, key, metric, dimensions, comparison, mode: rule.mode, limit }
  if (candidate?.status)
    return { ...evidence, status: 'execution-failed', reason: 'candidate-execution-failed' }
  const target = exact(candidate?.samples ?? [], key, dimensions, metric)
  if (target.status !== 'collected') return { ...evidence, status: target.status }
  if (comparison !== 'scaling' && baseline?.status) {
    return {
      ...evidence,
      value: target.value,
      status: 'incomparable',
      reason: 'reference-execution-failed',
    }
  }
  const source =
    comparison === 'scaling'
      ? exact(candidate?.samples ?? [], key, from, metric)
      : exact(baseline?.samples ?? [], key, dimensions, metric)
  if (source.status !== 'collected') {
    return {
      ...evidence,
      value: target.value,
      status: 'incomparable',
      reason: `reference-${source.status}`,
    }
  }
  if (
    !(comparison === 'scaling' && typeof rule.dimensions.scalePath === 'string'
      ? scalingComparable(source.sample, target.sample, candidate)
      : comparable(
          source.sample,
          target.sample,
          comparison === 'scaling' ? candidate : baseline,
          candidate,
        ))
  ) {
    return {
      ...evidence,
      value: target.value,
      status: 'incomparable',
      reason: 'measurement-mismatch',
    }
  }
  const delta = target.value - source.value
  const difference = {
    before: source.value,
    value: target.value,
    delta,
    percent: source.value === 0 ? null : (delta * 100) / source.value,
  }
  const status =
    comparison === 'absolute'
      ? absoluteStatus(source.value, target.value, limit)
      : delta > limit
        ? 'new-regression'
        : 'within-budget'
  const exception = exceptions.find(
    (entry) =>
      entry.budget === id &&
      entry.expires >= date &&
      entry.maximum >= (comparison === 'absolute' ? target.value : delta),
  )
  return {
    ...evidence,
    ...difference,
    status: !within.has(status) && exception ? 'excepted' : status,
    ...(exception && !within.has(status) ? { exception, withoutException: status } : {}),
  }
}

/** 验证预算和例外引用，拒绝重复预算键。 */
export function validatePolicy(policy) {
  const ids = new Set()
  for (const rule of policy.budgets) {
    const id = budgetId(rule)
    if (
      ids.has(id) ||
      !['sql', 'bundle'].includes(rule.check) ||
      !['report', 'strict'].includes(rule.mode) ||
      !['absolute', 'delta', 'scaling'].includes(rule.comparison) ||
      !rule.key ||
      !rule.metric ||
      !rule.dimensions ||
      (rule.comparison === 'scaling' && (!rule.from || same(rule.dimensions, rule.from))) ||
      !Number.isFinite(rule.limit) ||
      rule.limit < 0 ||
      !Array.isArray(rule.triggers) ||
      !rule.triggers.length ||
      rule.triggers.some(
        (path) =>
          typeof path !== 'string' ||
          !path ||
          path.startsWith('/') ||
          path.split('/').includes('..'),
      ) ||
      !rule.source ||
      !rule.owner ||
      (rule.expectedBatches !== undefined &&
        (rule.check !== 'sql' ||
          rule.comparison !== 'scaling' ||
          rule.mode !== 'report' ||
          !Array.isArray(rule.expectedBatches) ||
          rule.expectedBatches.some(
            (entry) =>
              !entry ||
              typeof entry.fingerprint !== 'string' ||
              !entry.source ||
              !entry.verb ||
              !Number.isInteger(entry.batchSize) ||
              entry.batchSize <= 1 ||
              !Number.isInteger(entry.fixedExecutions) ||
              entry.fixedExecutions < 0 ||
              !entry.reason,
          )))
    )
      throw new Error(`预算配置错误 ${id}`)
    ids.add(id)
  }
  const exemptions = new Set()
  for (const exception of policy.exceptions) {
    const expiry = new Date(`${exception.expires}T00:00:00.000Z`)
    if (
      exemptions.has(exception.budget) ||
      !ids.has(exception.budget) ||
      !exception.reason ||
      !exception.owner ||
      !Number.isFinite(expiry.getTime()) ||
      expiry.toISOString().slice(0, 10) !== exception.expires ||
      !Number.isFinite(exception.maximum)
    )
      throw new Error('预算例外配置错误')
    exemptions.add(exception.budget)
  }
}

/** 按目标分支的规则判断本次计划是否必须交付该样本。 */
export function requiredByPolicy(rule, files, plan) {
  return (
    Object.hasOwn(plan.selected[rule.check] ?? {}, rule.key) ||
    files.some((file) => rule.triggers.some((path) => file === path || file.startsWith(path + '/')))
  )
}
