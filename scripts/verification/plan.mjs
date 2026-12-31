import { createHash } from 'node:crypto'

function canonical(value) {
  if (value === null || typeof value === 'boolean' || typeof value === 'string') return value
  if (Number.isFinite(value)) return value
  if (Array.isArray(value)) return Array.from(value, canonical)
  if (value && typeof value === 'object' && Object.getPrototypeOf(value) === Object.prototype) {
    return Object.fromEntries(
      Object.keys(value)
        .sort()
        .map((key) => [key, canonical(value[key])]),
    )
  }
  throw new Error('证据仅接受有限的 JSON 值')
}

/** 对确定性 JSON 计算内容摘要，数组保留顺序和重复实例。 */
export function digest(value) {
  return createHash('sha256')
    .update(JSON.stringify(canonical(value)))
    .digest('hex')
}

function freeze(value) {
  if (value && typeof value === 'object') {
    for (const child of Object.values(value)) freeze(child)
    Object.freeze(value)
  }
  return value
}

const identifier = /^[a-zA-Z0-9][a-zA-Z0-9_.:-]{0,127}$/
const streamId = (s) => text(s) && /^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$/.test(s)
const commit = /^(?:[0-9a-f]{40}|[0-9a-f]{64})$/
const sha = /^[0-9a-f]{64}$/
const positive = (n) => Number.isSafeInteger(n) && n > 0
const text = (s) =>
  typeof s === 'string' && s.trim() && s.length <= 1024 && !/[\x00-\x1f\x7f]/.test(s)
const id = (s) => text(s) && identifier.test(s)
const object = (v) => v !== null && typeof v === 'object' && !Array.isArray(v)
const unique = (values) => new Set(values).size === values.length
const list = (a, check) => Array.isArray(a) && a.every(check)

function fields(obj, allowed) {
  if (!object(obj) || Object.keys(obj).some((k) => !allowed.includes(k)))
    throw new Error('计划包含未登记字段')
}

function metadata(value) {
  if (Array.isArray(value)) value.forEach(metadata)
  else if (object(value)) {
    for (const [name, child] of Object.entries(value)) {
      if (
        !id(name) ||
        /password|cookie|secret|credential|token|authorization|raw|body|stack/i.test(name)
      ) {
        throw new Error('请先移除敏感元数据')
      }
      metadata(child)
    }
  } else if (typeof value === 'string' && (!id(value) || /^(?:sk-|ghp_|bearer|eyJ)/i.test(value))) {
    throw new Error('元数据只接受受控标识')
  }
}

function validateProducer(p) {
  fields(p, [
    'producerId',
    'runner',
    'shard',
    'side',
    'native',
    'required',
    'maxRetries',
    'cleanupRequired',
    'items',
    'selection',
  ])
  fields(p.native, ['workflow', 'run', 'job', 'attempt'])

  if (
    !object(p) ||
    !streamId(p.producerId) ||
    !id(p.runner) ||
    !positive(p.shard) ||
    !['baseline', 'candidate'].includes(p.side) ||
    !object(p.native) ||
    ![p.native.workflow, p.native.run, p.native.job].every(id) ||
    !positive(p.native.attempt) ||
    typeof p.required !== 'boolean' ||
    typeof p.cleanupRequired !== 'boolean' ||
    !Number.isSafeInteger(p.maxRetries) ||
    p.maxRetries < 0 ||
    p.maxRetries > 100 ||
    !Array.isArray(p.items)
  )
    throw new Error('无效生产者或分片')
  if (p.selection) {
    const { discovered, current, candidate, invocation } = p.selection
    const expanded = expandSelection(discovered, current.selected, candidate.selected, invocation)
    if (
      digest(p.selection) !== digest(expanded) ||
      digest(expanded.adopted) !== digest(p.items.map((item) => item.key))
    ) {
      throw new Error('采用范围与原生展开不符')
    }
  }
  for (const item of p.items) {
    fields(item, ['key', 'targets', 'sampleRequired'])

    if (
      !object(item) ||
      !id(item.key) ||
      typeof item.sampleRequired !== 'boolean' ||
      !list(item.targets, (t) => object(t) && id(t.id) && list(t.steps, id) && unique(t.steps)) ||
      !unique(item.targets.map((t) => t.id))
    )
      throw new Error('执行键、目标或必要步骤无效')
    for (const target of item.targets) fields(target, ['id', 'steps'])
  }
}

function validate(input) {
  fields(input, [
    'version',
    'workspaceId',
    'baseCommit',
    'candidateCommit',
    'workspaceDigest',
    'mode',
    'scope',
    'source',
    'policy',
    'tools',
    'environment',
    'sampling',
    'resources',
    'producers',
    'changes',
    'references',
    'systemGaps',
    'notApplicable',
  ])
  for (const value of [
    input.policy,
    input.tools,
    input.environment,
    input.sampling,
    input.changes,
    input.references,
    input.systemGaps,
    input.notApplicable,
  ])
    metadata(value)
  if (input.notApplicable && !list(input.notApplicable, (row) => id(row.runner) && id(row.reason)))
    throw new Error('未声明不适用原因')

  if (
    input.version !== 1 ||
    !streamId(input.workspaceId) ||
    ![input.baseCommit, input.candidateCommit].every((v) => text(v) && commit.test(v)) ||
    !text(input.workspaceDigest) ||
    !sha.test(input.workspaceDigest) ||
    !['fixed', 'workspace'].includes(input.mode) ||
    !['local', 'ci', 'import'].includes(input.source) ||
    !['targeted', 'affected', 'full'].includes(input.scope) ||
    ![input.policy, input.tools, input.environment, input.sampling].every(object) ||
    !Array.isArray(input.producers) ||
    !Array.isArray(input.resources)
  )
    throw new Error('无效验证计划')
  input.producers.forEach(validateProducer)
  const byId = new Map(input.producers.map((p) => [p.producerId, p]))
  if (
    byId.size !== input.producers.length ||
    !unique(input.producers.map((p) => digest([p.runner, p.side, p.native, p.shard])))
  ) {
    throw new Error('重复生产者或原生分片')
  }
  for (const r of input.resources) {
    fields(r, ['id', 'owner', 'isolation', 'cleanupRequired'])
    const owner = byId.get(r.owner)
    if (
      !owner ||
      !id(r.id) ||
      !['exclusive', 'isolated'].includes(r.isolation) ||
      typeof r.cleanupRequired !== 'boolean' ||
      (r.cleanupRequired && !owner.cleanupRequired)
    ) {
      throw new Error('资源缺少隔离或清理责任')
    }
  }
  if (!unique(input.resources.map((r) => r.id))) throw new Error('资源重复登记')
}

/** 冻结实际采用的原生计划及其策略、发现清单和输入，展示标签由运行清单另存。 */
export function freezePlan(input) {
  const data = canonical(input)
  if (
    !object(data) ||
    ['planDigest', 'label', 'initiator', 'verificationId', 'attempt'].some((k) =>
      Object.hasOwn(data, k),
    )
  ) {
    throw new Error('运行或展示字段不能进入计划')
  }
  validate(data)
  return freeze({ ...data, planDigest: digest(data) })
}

/** 从持久化计划重新计算摘要并检查格式。 */
export function assertPlan(plan) {
  const { planDigest, ...input } = plan
  if (freezePlan(input).planDigest !== planDigest) throw new Error('计划摘要不符')
  return plan
}

/** 生产者和外层尝试共用的身份，原生 attempt 另存于 native。 */
export function binding(plan, verificationId, attempt = 1) {
  if (!streamId(verificationId) || !positive(attempt)) throw new Error('运行或尝试无效')
  const { workspaceId, baseCommit, candidateCommit, workspaceDigest, planDigest } = plan
  return {
    workspaceId,
    verificationId,
    attempt,
    baseCommit,
    candidateCommit,
    workspaceDigest,
    planDigest,
  }
}

/** 按原生发现清单展开选择，重复名称保留全部实例；候选只参与对照。 */
export function expandSelection(discovered, current, candidate, invocation = 'selected') {
  if (
    !['full', 'selected'].includes(invocation) ||
    ![discovered, current, candidate].every((keys) => list(keys, id))
  ) {
    throw new Error('无效发现清单')
  }
  const inventory = new Set(discovered)
  function expand(keys) {
    const wanted = new Set(keys)
    const unknown = [...wanted].filter((key) => !inventory.has(key))
    const full = invocation === 'full' || unknown.length > 0
    return {
      selected: keys,
      unknown,
      expected: discovered.filter((key) => full || wanted.has(key)),
    }
  }
  const active = expand(current)
  const proposed = expand(candidate)
  const before = new Set(active.expected)
  const after = new Set(proposed.expected)
  return freeze(
    canonical({
      discovered,
      invocation,
      current: active,
      candidate: proposed,
      adopted: active.expected,
      added: proposed.expected.filter((key) => !before.has(key)),
      removed: active.expected.filter((key) => !after.has(key)),
      retained: active.expected.filter((key) => after.has(key)),
    }),
  )
}
