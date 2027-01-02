#!/usr/bin/env node
import { execFileSync } from 'node:child_process'
import { readFileSync, writeFileSync, appendFileSync, realpathSync } from 'node:fs'
import { resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

import { digest } from '../verification/plan.mjs'
import { frontendImpact } from './frontend-impact.mjs'

// 领域选择只允许由基线版本的本文件授权；未知输入继续全量。
export const domains = [
  'documentation',
  'backend',
  'performance',
  'release',
  'frontend',
  'vitest',
  'browser',
  'e2e',
  'builds',
  'workers',
  'graphql',
  'health',
  'route',
  'devhub',
  'icons',
  'edge',
  'apiworker',
  'assets',
  'status',
  'iconsrelease',
  'typecheck',
]
const all = (reason) =>
  Object.fromEntries(domains.map((name) => [name, { selected: true, reason }]))
const sha = /^[0-9a-f]{40}$/
const documentation = (p) =>
  /^(?:docs\/|\.agents\/skills\/|\.codex\/skills\/)/.test(p) ||
  /(?:^|\/)(?:README|AGENTS|CHANGELOG)\.md$/.test(p)
const policyInput = (p) =>
  /^\.github\//.test(p) ||
  /^scripts\/(?:ci|testgraph|verification|scenarios)\//.test(p) ||
  ['package.json', 'pnpm-lock.yaml', 'pnpm-workspace.yaml', 'Makefile', 'codegen.ts'].includes(p)

/** Docker COPY边界改变时撤销静态路径免检，等待受信策略更新。 */
export function releaseBoundaryKnown(source) {
  const copies = source
    .split('\n')
    .filter((line) => /^\s*COPY /i.test(line))
    .map((line) => line.trim())
    .join('\n')
  return digest(copies) === '6678b40870fabeaaf2996a90a7a29dc77ba81c5b5d6e1eea03a6954596d4b737'
}

/** 解析原生Git NUL记录，保留删改名双侧路径。 */
export function parseChanges(output) {
  const rows = output.split('\0')
  if (rows.at(-1) === '') rows.pop()
  const changes = []
  for (let i = 0; i < rows.length;) {
    const status = rows[i++]
    if (!/^[ACDMRTUXB][0-9]*$/.test(status)) throw new Error('Invalid git change status')
    const count = /^[RC]/.test(status) ? 2 : 1
    const paths = rows.slice(i, i + count)
    i += count
    if (
      paths.length !== count ||
      paths.some((p) => !p || p.startsWith('/') || p.split('/').includes('..'))
    )
      throw new Error('Invalid changed path')
    changes.push({ status, paths })
  }
  return changes
}

const buildApplications = ['apply', 'community', 'landing', 'workspace', 'press']
export const frontendApplications = ['core', 'workspace', 'community', 'apply', 'landing', 'inspire-me']
const criticalApplications = ['workspace', 'landing', 'auth']
const fullTargets = () => ({
  frontend: [...frontendApplications],
  reactDoctor: [...frontendApplications],
  e2e: [...criticalApplications],
  vitest: ['full-suite'],
  browser: ['full-suite'],
  backendCapabilities: ['native', 'validate', 'integration', 'contracts', 'search'],
})

/** 目标与领域来自同一受信策略；独立测试可直接选中，生产图证据不足保留原生全量。 */
export function independentBackendTest(source) {
  if (typeof source !== 'string' || source.length > 65536) return false
  const modules = [...source.matchAll(/\bdefmodule\s+([A-Z][\w.]*)\s+do\b/g)]
  return modules.length === 1 && modules[0][1].endsWith('Test') &&
    !/\bdefmacro[p]?\b|\b(?:quote|unquote|unquote_splicing)\b|\b(?:Code|Module)\s*\.|@external_resource|\brequire_file\b|\beval_file\b|\bcompile_file\b/.test(source)
}

/** 以未裁剪的Git双侧测试源码生成身份摘要和独立性证据，供计划与执行器一致核对。 */
export function backendTestEvidence(before, after) {
  return {
    before: before === null ? null : digest(before),
    after: after === null ? null : digest(after),
    independent: independentBackendTest(after) && (before === null || independentBackendTest(before)),
  }
}

const runtimeChanges = (changes) => changes.filter((c) => !c.paths.every(documentation))

/** 只接收完整原生根清单和未知消费者必跑集；独立核销另从Git双树重新生成。 */
function frontendTargets(changes, scope) {
  if (!scope) return ['full-suite']
  const { files, evidence } = scope
  if (!Array.isArray(files) || !evidence || evidence.schema !== 1) throw Error('Invalid frontend evidence')
  if (files.length === 1 && files[0] === 'full-suite') return files
  const native = evidence.nativeFiles
  if (evidence.reason !== 'dual-static-closure-with-mandatory-unknown-consumers' ||
      evidence.parser?.name !== 'Bun.Transpiler' || evidence.parser?.version !== '1.5.0' ||
      !Array.isArray(native) || new Set(native).size !== native.length ||
      evidence.nativeInventoryDigest !== digest(native) ||
      new Set(files).size !== files.length || files.some((f) => !native.includes(f)) ||
      evidence.selectedFilesDigest !== digest([...files].sort()) ||
      JSON.stringify(evidence.changed) !== JSON.stringify(runtimeChanges(changes)) ||
      ![evidence.beforeGraphDigest,evidence.afterGraphDigest,evidence.rootInputsDigest].every((s) => /^[0-9a-f]{64}$/.test(s)))
    throw Error('Unproven frontend file selection')
  const mandatory = evidence.mandatoryNativeIndexes
  const unknown = Object.values(evidence.unknownConsumers || {}).flat()
  if (!Array.isArray(mandatory) ||
      [...mandatory,...unknown].some((i) => !Number.isInteger(i) || i < 0 || i >= native.length) ||
      mandatory.some((i) => !files.includes(native[i])) ||
      unknown.some((i) => !mandatory.includes(i))) throw Error('Missing mandatory unknown frontend consumers')
  for (const change of runtimeChanges(changes))
    if (/^[AM]$/.test(change.status)) for (const path of change.paths)
      if (native.includes(path) && !files.includes(path)) throw Error('Changed native frontend test omitted')
  return [...files].sort()
}

function executionTargets(changes, selected, testEvidence, frontendScope) {
  const paths = changes.flatMap((c) => c.paths).filter((p) => !documentation(p))
  const frontend = new Set()
  const e2e = new Set()
  let browser = false
  for (const p of paths) {
    const app = p.match(/^frontend\/(core|workspace|community|apply|landing|inspire-me)\//)?.[1]
    if (app) {
      if (app === 'core') frontendApplications.forEach((t) => frontend.add(t))
      else frontend.add(app)
      if (/\.test\.[jt]sx?$/.test(p)) continue
      if (app === 'landing') e2e.add('landing')
      else if (app === 'workspace') { e2e.add('workspace'); e2e.add('auth'); browser = true }
      else if (app === 'core') { criticalApplications.forEach((t) => e2e.add(t)); browser = true }
      else if (app !== 'inspire-me') browser = true
      continue
    }
    // 其余已经选中的公共消费者没有独立范围证明，保留完整目标。
    if (selected.has('frontend')) frontendApplications.forEach((t) => frontend.add(t))
    if (selected.has('e2e')) criticalApplications.forEach((t) => e2e.add(t))
    if (selected.has('browser')) browser = true
  }
  const tests = changes.filter((c) => !c.paths.every(documentation))
  const directVitest = tests.length > 0 && tests.every((c) =>
    /^[AM]$/.test(c.status) && c.paths.length === 1 &&
    /^frontend\/(?:core|workspace|community|apply|landing|inspire-me)\/.*\.test\.[jt]sx?$/.test(c.paths[0]),
  )
  const directBackend = tests.length > 0 && tests.every((c) =>
    /^[AM]$/.test(c.status) && c.paths.length === 1 &&
    /^backend\/api\/test\/.*_test\.exs$/.test(c.paths[0]) && testEvidence[c.paths[0]]?.independent === true,
  )
  return {
    targets: {
      frontend: selected.has('frontend') ? frontendApplications.filter((t) => frontend.has(t)) : [],
      reactDoctor: selected.has('frontend') && !directVitest ? frontendApplications.filter((t) => frontend.has(t)) : [],
      e2e: selected.has('e2e') ? criticalApplications.filter((t) => e2e.has(t)) : [],
      vitest: selected.has('vitest') ? directVitest ? tests.map((c) => c.paths[0]).sort() : frontendTargets(changes, frontendScope) : [],
      browser: selected.has('browser') && browser ? ['full-suite'] : [],
      backendCapabilities: !selected.has('backend') ? [] : !directBackend
        ? ['native', 'validate', 'integration', 'contracts', 'search']
        : tests.some((c) => /\/search\/(?:switch_proof|comment_index)_test\.exs$/.test(c.paths[0]))
          ? ['native', 'search'] : ['native'],
    },
    backendFiles: selected.has('backend') ? directBackend ? tests.map((c) => c.paths[0].replace('backend/api/', '')).sort() : ['full-suite'] : [],
  }
}
const releaseInput = (p) =>
  /^backend\/api\/(?:Dockerfile$|\.dockerignore$|mix\.(?:exs|lock)$|config\/(?:config|prod|runtime)\.exs$|scripts\/production_seed\.sh$|(?:priv|lib|assets|rel)\/)/.test(
    p,
  )

/** 按受信基线的领域输入闭包选择；未知或缺证输入全量。 */
export function classify(changes, { trusted = true, forceFull = false, testEvidence = {}, frontendScope = null } = {}) {
  const paths = changes.flatMap((c) => c.paths)
  const full = (reason) => ({
    mode: 'full',
    domains: all(reason),
    buildTargets: [...buildApplications],
    graphqlRuntime: true,
    graphqlSchema: true,
    targets: fullTargets(),
    backendFiles: ['full-suite'],
  })
  if (!trusted || forceFull || !paths.length)
    return full(
      !trusted ? 'baseline-policy-missing' : forceFull ? 'explicit-full' : 'empty-change-evidence',
    )
  if (paths.some(policyInput)) return full('shared-policy-or-toolchain-input')
  let graphqlRuntime = false, graphqlSchema = false
  const selected = new Set(['documentation', 'graphql']),
    targets = new Set()
  const select = (...names) => names.forEach((n) => selected.add(n))
  const builds = (...names) => {
    select('builds')
    names.forEach((n) => targets.add(n))
    if (names.some((n) => n !== 'press')) select('workers')
  }
  for (const p of paths) {
    // 发布镜像按真实Docker上下文闭包；不把test/dev/scripts算入生产镜像。
    if (releaseInput(p)) select('release')
    if (p.startsWith('.agents/skills/icons/')) {
      select('icons')
      continue
    }
    if (p.startsWith('docs/infra/contracts/')) {
      select('health')
      continue
    }
    if (documentation(p)) continue
    if (p.startsWith('backend/api/test/') && /\.(?:ex|exs)$/.test(p)) {
      select('backend')
      if (p.startsWith('backend/api/test/performance/')) select('performance')
      continue
    }
    if (/^backend\/api\/(?:dev|scripts)\//.test(p)) {
      graphqlRuntime = true
      graphqlSchema = true
      select('backend', 'browser', 'e2e', 'performance')
      continue
    }
    if (
      /^backend\/api\/(?:lib|config|priv|assets|rel)\//.test(p) ||
      /^backend\/api\/(?:mix\.(?:exs|lock)|Dockerfile|\.dockerignore)$/.test(p)
    ) {
      graphqlRuntime = true
      graphqlSchema = true
      select('backend', 'browser', 'e2e', 'performance')
      if (p.endsWith('/linked_checkout_guard.exs')) select('devhub')
      continue
    }
    if (
      /^frontend\/(?:core|apply|community|workspace|landing|inspire-me)\/.*\.test\.[jt]sx?$/.test(p)
    ) {
      select('vitest', 'frontend')
      continue
    }
    const application = p.match(/^frontend\/(apply|community|landing|workspace)\//)?.[1]
    if (application) {
      graphqlRuntime = true
      select('frontend', 'vitest', 'browser', 'e2e', 'performance', 'icons')
      builds(application)
      continue
    }
    if (/^frontend\/(?:core|inspire-me|widget)\//.test(p)) {
      graphqlRuntime = true
      // credentials原生测试直接消费生成操作；Core公共图未证明独立时保留后端。
      if (p.startsWith('frontend/core/')) select('backend')
      select('frontend', 'vitest', 'browser', 'e2e', 'performance', 'icons')
      builds('apply', 'community', 'landing', 'workspace')
      continue
    }
    if (p.startsWith('frontend/icons/')) {
      select(
        'icons',
        'iconsrelease',
        'edge',
        'apiworker',
        'frontend',
        'vitest',
        'browser',
        'e2e',
        'performance',
      )
      builds('apply', 'community', 'landing', 'workspace')
      continue
    }
    if (p.startsWith('frontend/e2e/')) {
      select('e2e', 'browser')
      continue
    }
    if (p.startsWith('backend/press/') || p.startsWith('ops/press/')) {
      builds('press')
      continue
    }
    if (p.startsWith('local/dev-hub/')) {
      select('devhub')
      continue
    }
    if (p.startsWith('contracts/services/health/')) {
      select('health')
      continue
    }
    if (p.startsWith('ops/status/')) {
      select('status')
      continue
    }
    if (p.startsWith('ops/postgres/')) {
      select('backend', 'browser', 'e2e', 'performance')
      continue
    }
    if (p.startsWith('backend/assets-hub/')) {
      select('assets', 'browser', 'e2e')
      continue
    }
    if (p === 'packages/contracts/mcp/tools.contract.json') {
      select('backend', 'frontend', 'vitest', 'browser', 'e2e')
      builds('workspace')
      continue
    }
    if (p.startsWith('packages/route-contract/')) {
      // 实际消费者含Core GraphQL代理、Community公共路径、Auth与Edge Router。
      select(
        'route',
        'edge',
        'apiworker',
        'frontend',
        'vitest',
        'browser',
        'e2e',
        'performance',
        'typecheck',
      )
      builds('apply', 'community', 'landing', 'workspace')
      continue
    }
    if (p.startsWith('infra/edge-router/')) {
      select('route', 'edge', 'apiworker', 'browser', 'e2e')
      continue
    }
    // 宏、动态边和未登记的公共包仍缺少闭包证明。
    return full('runtime-shared-or-unknown-input')
  }
  const scope = executionTargets(changes, selected, testEvidence, frontendScope)
  if (!scope.targets.e2e.length) selected.delete('e2e')
  if (!scope.targets.browser.length) selected.delete('browser')
  if (!scope.targets.vitest.length) selected.delete('vitest')
  return {
    mode: 'selected',
    ...scope,
    graphqlRuntime,
    graphqlSchema,
    buildTargets: buildApplications.filter((n) => targets.has(n)),
    domains: Object.fromEntries(
      domains.map((name) => [
        name,
        {
          selected: selected.has(name),
          reason: selected.has(name)
            ? name === 'documentation'
              ? 'mandatory-source-documentation'
              : 'proven-path-ownership'
            : 'proven-unrelated-input',
        },
      ]),
    ),
  }
}

/** PR容量由受信成本直接给出，消费侧不再排队读取独立history job。 */
function scheduling(targets) {
  let history = { timings: {} }
  try { history = JSON.parse(readFileSync(new URL('./frontend-vitest-history.json', import.meta.url), 'utf8')) } catch { /* 缺历史只影响容量，不减免覆盖。 */ }
  const observed = Object.values(history.timings || {}).filter((n) => Number.isFinite(n) && n > 0).sort((a,b) => a-b)
  const fallback = observed[Math.floor(observed.length / 2)] || 1000
  const full = targets.vitest.includes('full-suite')
  const files = full ? Object.keys(history.timings || {}) : targets.vitest
  const workMs = files.reduce((sum, file) => sum + (history.timings?.[file] || fallback), 0) / 2
  const count = !targets.vitest.length ? 0 : full && !observed.length ? 2 : Math.max(1, Math.min(2, files.length || 1, Math.ceil(workMs / 120000) || 1))
  return { vitest: { count, matrix: Array.from({length: count}, (_,i) => i+1), workMs, preparationMs: 30000, history: digest(history), reason: 'trusted-cost-two-workers-120s-execution-budget' } }
}

/** 绑定累计变更、策略和实际执行树，生成不可混用的计划身份。 */
export function makePlan({
  base,
  head,
  execution,
  tree,
  mergeBase,
  changes,
  trusted = true,
  policy,
  forceFull = false,
  testEvidence = {},
  frontendScope = null,
}) {
  if (![base, head, execution, tree, mergeBase].every((s) => sha.test(s)))
    throw new Error('Plan requires exact commit/tree identities')
  const selection = classify(changes, { trusted, forceFull, testEvidence, frontendScope })
  const plan = {
    schema: 1,
    base,
    head,
    execution,
    tree,
    mergeBase,
    policy,
    changes,
    testEvidence,
    frontendEvidence: selection.mode === 'selected' ? frontendScope?.evidence || null : null,
    ...selection,
    scheduling: scheduling(selection.targets),
  }
  return { ...plan, id: digest(plan) }
}

/** 核对计划摘要、语义选择与必跑集，拒绝候选自证免检。 */
export function verifyPlan(plan) {
  if (
    plan?.schema !== 1 ||
    !plan.domains ||
    Object.keys(plan.domains).sort().join() !== [...domains].sort().join()
  )
    throw new Error('Invalid plan domain manifest')
  const { id, ...payload } = plan
  if (id !== digest(payload)) throw new Error('Plan identity mismatch')
  if (![plan.base, plan.head, plan.execution, plan.tree, plan.mergeBase].every((s) => sha.test(s)))
    throw new Error('Invalid revision identity')
  for (const value of Object.values(plan.domains))
    if (
      typeof value.selected !== 'boolean' ||
      !value.reason ||
      (!value.selected && value.reason !== 'proven-unrelated-input')
    )
      throw new Error('Unproven exemption')
  if (!sha.test(plan.policy)) throw new Error('Invalid trusted policy identity')
  if (
    !Array.isArray(plan.buildTargets) ||
    new Set(plan.buildTargets).size !== plan.buildTargets.length ||
    plan.buildTargets.some((n) => !buildApplications.includes(n))
  )
    throw new Error('Invalid application scope')
  if (typeof plan.graphqlRuntime !== 'boolean' || typeof plan.graphqlSchema !== 'boolean') throw new Error('Invalid GraphQL execution scope')
  if (!plan.testEvidence || typeof plan.testEvidence !== 'object' || Array.isArray(plan.testEvidence))
    throw new Error('Missing test source evidence')
  for (const [path, evidence] of Object.entries(plan.testEvidence))
    if (!/^backend\/api\/test\/.*_test\.exs$/.test(path) ||
        !plan.changes.some((c) => c.paths.includes(path)) ||
        !evidence || typeof evidence.independent !== 'boolean' ||
        ![evidence.before, evidence.after].every((v) => v === null || /^[0-9a-f]{64}$/.test(v)) ||
        (evidence.independent && !evidence.after)) throw new Error('Invalid test source evidence')
  if (plan.frontendEvidence &&
      (plan.frontendEvidence.base !== plan.mergeBase || plan.frontendEvidence.head !== plan.head || plan.frontendEvidence.execution !== plan.execution))
    throw Error('Frontend evidence revision drift')
  const expected = classify(plan.changes, { forceFull: plan.mode === 'full', testEvidence: plan.testEvidence,
    frontendScope: plan.frontendEvidence ? {files:plan.targets.vitest,evidence:plan.frontendEvidence} : null })
  if (JSON.stringify(plan.scheduling) !== JSON.stringify(scheduling(plan.targets))) throw new Error('Scheduling is not authorized by policy')
  for (const key of ['targets', 'backendFiles'])
    if (JSON.stringify(plan[key]) !== JSON.stringify(expected[key]))
      throw new Error(`Selection is not authorized by policy: ${key}`)
  if (
    plan.mode === 'selected' &&
    ['domains', 'buildTargets', 'graphqlRuntime', 'graphqlSchema'].some((key) =>
      JSON.stringify(plan[key]) !== JSON.stringify(expected[key]),
    )
  ) throw new Error('Selection is not authorized by policy')
  if (!['full', 'selected'].includes(plan.mode)) throw new Error('Invalid coverage mode')
  if (
    !plan.domains.documentation.selected ||
    (plan.mode === 'full' &&
      (!plan.graphqlRuntime || !plan.graphqlSchema || Object.values(plan.domains).some((v) => !v.selected) ||
        JSON.stringify(plan.buildTargets) !== JSON.stringify(buildApplications)))
  )
    throw new Error('Incomplete mandatory coverage')
  return plan
}

/** 将单领域结果与原计划逐项核对，保留失败及取消语义。 */
export function reconcile(plan, results, { execution, head } = {}) {
  verifyPlan(plan)
  if (execution !== plan.execution || head !== plan.head) throw new Error('Receipt revision drift')
  const errors = []
  for (const [domain, selection] of Object.entries(plan.domains)) {
    const actual = results[domain]
    if (!actual) {
      errors.push(`${domain}: missing result`)
      continue
    }
    if (selection.selected ? actual !== 'success' : actual !== 'skipped')
      errors.push(
        `${domain}: expected ${selection.selected ? 'success' : 'skipped'}, got ${actual}`,
      )
  }
  if (Object.keys(results).some((d) => !domains.includes(d)))
    errors.push('Unexpected domain result')
  return {
    schema: 1,
    planId: plan.id,
    execution,
    head,
    covered: Object.keys(plan.domains),
    errors,
    success: errors.length === 0,
  }
}

function main() {
  const [command, ...args] = process.argv.slice(2)
  if (command === 'create') {
    const [rootArg, base, head, execution, out, policy, mode] = args
    const root = resolve(rootArg)
    const git = (...a) => execFileSync('git', a, { cwd: root, encoding: 'utf8' }).trimEnd()
    const trusted = mode !== 'bootstrap'
    let forceFull = mode !== 'selected'
    if (!forceFull) {
      try {
        forceFull = !releaseBoundaryKnown(git('show', `${base}:backend/api/Dockerfile`))
      } catch {
        forceFull = true
      }
    }
    const mergeBase = git('merge-base', base, head)
    const tree = git('rev-parse', `${execution}^{tree}`)
    // --name-status -z 保留删除、重命名的双侧路径；合并后的实际执行树另记身份。
    const changes = parseChanges(
      execFileSync('git', ['diff', '--name-status', '-z', '--find-renames', mergeBase, head], {
        cwd: root,
        encoding: 'utf8',
      }),
    )
    const testEvidence = {}
    const source = (revision, path) => {
      try { return execFileSync('git', ['show', `${revision}:${path}`], { cwd: root, encoding: 'utf8' }) } catch { return null }
    }
    // 全量计划没有按文件免检，稀疏检出时无需逐个拉取两侧测试源码。
    for (const change of forceFull ? [] : changes)
      if (/^[AM]$/.test(change.status) && change.paths.length === 1 &&
          /^backend\/api\/test\/.*_test\.exs$/.test(change.paths[0])) {
        const path = change.paths[0]
        testEvidence[path] = backendTestEvidence(change.status === 'A' ? null : source(mergeBase, path), source(execution, path))
        if (change.status === 'M' && !testEvidence[path].before) testEvidence[path].independent = false
      }
    let frontendScope = null
    const preliminary = classify(changes, { trusted, forceFull, testEvidence })
    if (preliminary.mode === 'selected' && preliminary.domains.vitest.selected &&
        preliminary.targets.vitest.includes('full-suite') &&
        changes.some((c) => c.paths.some((p) => /^frontend\/(?:apply|community|landing|workspace|inspire-me)\/src\/.*\.[tj]sx?$/.test(p) && !/\.test\.[tj]sx?$/.test(p)))) {
      const result = frontendImpact({root,base:mergeBase,head,execution,changes:runtimeChanges(changes)})
      writeFileSync(out+'.frontend-analysis.json', JSON.stringify(result,null,2)+'\n')
      frontendScope = {files:result.files,evidence:result.evidence}
      if (result.evidence.nativeFiles && result.files.length === result.evidence.nativeFiles.length)
        frontendScope = {files:['full-suite'],evidence:{schema:1,base:mergeBase,head,execution,changed:runtimeChanges(changes),reason:'unknown-consumers-require-complete-native-inventory',nativeInventoryDigest:result.evidence.nativeInventoryDigest,nativeFileCount:result.evidence.nativeFiles.length,fullEvidenceDigest:digest(result.evidence)}}
      console.log(JSON.stringify({phase:'frontend-impact',metrics:result.metrics,files:result.files.length,reason:frontendScope.evidence.reason}))
    }
    const plan = makePlan({
      base,
      head,
      execution,
      tree,
      mergeBase,
      changes,
      testEvidence,
      frontendScope,
      trusted,
      forceFull,
      policy,
    })
    writeFileSync(out, JSON.stringify(plan, null, 2) + '\n')
    if (process.env.GITHUB_OUTPUT) {
      appendFileSync(
        process.env.GITHUB_OUTPUT,
        `id=${plan.id}\nplan=${JSON.stringify(plan)}\n` +
          domains.map((d) => `${d}=${plan.domains[d].selected}\n`).join(''),
      )
    }
  } else if (command === 'reconcile') {
    const [planFile, resultsFile, out, execution, head] = args
    const result = reconcile(
      JSON.parse(readFileSync(planFile)),
      JSON.parse(readFileSync(resultsFile)),
      { execution, head },
    )
    writeFileSync(out, JSON.stringify(result, null, 2) + '\n')
    console.log(JSON.stringify(result))
    if (!result.success) process.exitCode = 1
  } else
    throw new Error(
      'Usage: pr-plan.mjs create ROOT BASE HEAD EXECUTION OUT POLICY [bootstrap|full] | reconcile PLAN RESULTS OUT EXECUTION HEAD',
    )
}
if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) main()
