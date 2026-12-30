import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'
import { analyze, seal } from '../testgraph/core.mjs'
import { identity } from '../resolver-precision/multi/select.mjs'
import { digest, expandSelection, freezePlan, binding } from './plan.mjs'
import { judge } from './judge.mjs'
import { nativeKey } from './native.mjs'

const fileKey = ({ env, file }) => JSON.stringify([env, file])
const fileOf = ({ env, file }) => ({ env, file })

// V3 的 ExUnit 键仅在同一执行环境内唯一。跨环境及参数实例保留完整身份。
function keyOf(test) {
  const key = nativeKey('exunit', { ...test, file: 'backend/api/' + test.file })
  return test.params === null ? key : 'exunit:' + digest(identity(test))
}

/**
 * current 来自独立的当前发现及合同核对。过期封套只提供失效原因。
 * 每个环境独立展开，保留原生发现顺序。动态命中只影响首批。
 */
export function planTestGraph(envelope, current) {
  const { expected, tests, required, workspace } = current
  const evidence = analyze(envelope, expected)
  const unknown = new Set(evidence.unknown)
  const inventory = new Map()
  const environments = new Map()
  const gaps = new Set()
  if (!Array.isArray(tests) || !tests.length || !Array.isArray(required)) {
    throw new Error('需要重新发现完整 ExUnit 清单及必测合同')
  }
  for (const test of tests) {
    const id = identity(test)
    if (inventory.has(id)) throw new Error('重复 ExUnit 身份，须重新发现')
    inventory.set(id, test)
    if (!environments.has(test.env)) environments.set(test.env, [])
    environments.get(test.env).push(test)
  }
  const files = new Map()
  const include = (test) => files.set(fileKey(test), fileOf(test))
  for (const test of required) {
    const id = identity(test)
    if (!inventory.has(id)) gaps.add('missing-' + digest(id))
    else include(test)
  }
  if (gaps.size) unknown.add('missing-required')
  if (!evidence.native) unknown.add('missing-native')
  if (!unknown.size) {
    const input = envelope.input
    if (digest(input.tests) !== digest(tests) || digest(input.required) !== digest(required)) {
      unknown.add('discovery-or-contract-changed')
    }
    for (const test of evidence.tests) {
      if (!inventory.has(identity(test))) unknown.add('unknown-test')
      include(test)
    }
    for (const file of [...evidence.native, ...evidence.files]) include(file)
  }
  const full = unknown.size > 0
  if (full) {
    files.clear()
    for (const test of tests) include(test)
  }
  const priority = new Set(full ? [] : evidence.priority.map(fileKey))
  const first = [...files.values()].filter((file) => priority.has(fileKey(file)))
  const producers = []
  const adopted = []
  for (const [env, rows] of environments) {
    const discovered = rows.map(keyOf)
    const selected = rows.filter((test) => files.has(fileKey(test)))
    if (!selected.length) continue
    const keys = selected.map(keyOf)
    const selection = expandSelection(discovered, keys, keys, full ? 'full' : 'selected')
    adopted.push(...selected)
    const producerId = 'exunit-' + digest(env)
    producers.push({
      producerId,
      runner: 'exunit',
      side: 'candidate',
      shard: current.ci?.partition ?? 1,
      native: current.ci?.native ?? {
        workflow: 'local',
        run: 'local',
        job: producerId,
        attempt: 1,
      },
      required: true,
      cleanupRequired: true,
      maxRetries: 0,
      selection,
      items: selection.adopted.map((key) => ({ key, targets: [], sampleRequired: false })),
    })
  }
  // 全量顺序单独冻结。任何历史提示都不能改变 adopted 或替代剩余批。
  const order = current.fullOrder ?? []
  const scheduled = new Set()
  for (const file of order) {
    const id = fileKey(file)
    if (!full || !files.has(id) || scheduled.has(id)) throw new Error('全量调度范围无效')
    scheduled.add(id)
  }
  const decision = {
    files: [...files.values()],
    tests: adopted,
    first:
      current.graph?.mode === 'merged'
        ? [...files.values()]
        : order.length
          ? order
              .filter(
                (item) =>
                  item.reasons.includes('previous-failure') ===
                  order[0].reasons.includes('previous-failure'),
              )
              .map(fileOf)
          : first.length
            ? first
            : [...files.values()],
    ...(order.length ? { order } : {}),
    unknown: [...unknown],
    invalidations: evidence.invalidations,
    reasons: evidence.reasons,
    impacted: evidence.impacted,
    counts: evidence.counts,
    native: evidence.native,
    requiresFull: full,
    feedbackOnly: true,
  }
  const plan = freezePlan({
    version: 1,
    workspaceId: workspace.workspaceId,
    baseCommit: workspace.baseCommit,
    candidateCommit: workspace.candidateCommit,
    workspaceDigest: workspace.workspaceDigest,
    mode: 'workspace',
    source: current.ci ? 'ci' : 'local',
    ...(current.graph ? { changes: workspace.changes ?? [] } : {}),
    scope: full ? 'full' : 'affected',
    policy: {
      ...(current.graph ? { graph: { ...current.graph, unknown: decision.unknown } } : {}),
      testgraph: 1,
      decision: digest(decision),
      current: digest(current),
    },
    tools: {},
    environment: {},
    sampling: {},
    resources: [],
    producers,
    systemGaps: [...gaps].map((id) => ({ id })),
  })
  return { plan, decision }
}

/** 全量调用使用当前原生清单。没有完整依赖图时不授予缩小范围的权限。 */
export function planFull({ workspace, version, head, rows, files, priority, cache = 'cold', ci }) {
  const tests = rows.map(({ file, module, name }) => ({
    env: version,
    file,
    module,
    name,
    params: null,
  }))
  const native = {
    base: head,
    head,
    complete: true,
    files: files.map((file) => ({ env: version, file })),
  }
  const input = {
    base: head,
    head,
    step: 0,
    tests,
    native,
    required: tests,
    proof: { inventory: true, patch: true, graph: false, bindings: false, contracts: true },
  }
  const envelope = seal(input, version)
  // 小样本热态 ABBA 对照，历史失败仍单独优先。
  const merged =
    files.length === 2 &&
    rows.length <= 12 &&
    priority.length === 1 &&
    !priority[0].reasons.includes('previous-failure')
  const byFile = new Map()
  for (const test of tests) {
    if (!byFile.has(test.file)) byFile.set(test.file, [])
    byFile.get(test.file).push(keyOf(test))
  }
  const hintsByFile = new Map(priority.map((p) => [p.file, p.reasons]))
  const graph = {
    cache,
    mode: merged ? 'merged' : priority.length ? 'priority' : 'native',
    files: [...byFile].map(([file, keys]) => ({
      pathDigest: createHash('sha256')
        .update('backend/api/' + file)
        .digest('hex'),
      keys,
      reasons: hintsByFile.get(file) ?? [],
    })),
  }
  const current = {
    ...(ci ? { ci } : {}),
    graph,
    expected: { schema: 1, version, digest: envelope.digest },
    workspace,
    tests,
    required: tests,
    fullOrder: priority
      .map((item) => ({ ...item, env: version }))
      .sort(
        (a, b) =>
          Number(b.reasons.includes('previous-failure')) -
          Number(a.reasons.includes('previous-failure')),
      ),
  }
  const { plan, decision } = planTestGraph(envelope, current)
  if (
    plan.scope !== 'full' ||
    decision.tests.length !== tests.length ||
    decision.files.length !== files.length ||
    plan.systemGaps.length
  )
    throw new Error('全量身份不完整')
  const hints = new Map(decision.order?.map((item) => [fileKey(item), item.reasons]))
  const groups = [[], [], []]
  for (const file of decision.files) {
    const reasons = hints.get(fileKey(file))
    const rank = !reasons ? 2 : reasons.includes('previous-failure') ? 0 : 1
    groups[rank].push(file.file)
  }
  const batches = groups.filter((group) => group.length)
  return { plan, decision, batches: !merged && batches.length > 1 ? batches : [[]] }
}

/** 重新核对当前输入，首批只报告进度，保留额外失败及缺失项。 */
export function feedbackTestGraph(plan, current, verificationId, reports) {
  if (plan.policy.testgraph !== 1) throw new Error('需要 TestGraph 计划')
  const stale = plan.policy.current !== digest(current)
  const result = judge(plan, binding(plan, verificationId), reports, {
    state: 'running',
    freshness: stale ? 'stale' : 'current',
  })
  return {
    freshness: result.freshness,
    verdict: stale && result.verdict !== 'failed' ? 'unknown' : result.verdict,
    completed: stale ? 0 : result.counts.completed,
    planned: result.counts.planned,
    failures: result.failures,
    extra: result.extra,
    missing: result.missing,
    reasons: stale
      ? [...result.reasons, { status: 'unknown', code: 'stale-evidence' }]
      : result.reasons,
    feedbackOnly: true,
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [command, ...paths] = process.argv.slice(2)
  if (command !== 'plan' || paths.length !== 2) {
    throw new Error('用法 node scripts/verification/testgraph.mjs plan <封套> <独立当前证据>')
  }
  const [envelope, current] = paths.map((path) => JSON.parse(readFileSync(path, 'utf8')))
  console.log(JSON.stringify(planTestGraph(envelope, current)))
}
