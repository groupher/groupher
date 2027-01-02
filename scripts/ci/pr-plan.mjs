#!/usr/bin/env node
import { execFileSync } from 'node:child_process'
import { readFileSync, writeFileSync, appendFileSync, realpathSync } from 'node:fs'
import { resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

import { digest } from '../verification/plan.mjs'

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
const releaseInput = (p) =>
  /^backend\/api\/(?:Dockerfile$|\.dockerignore$|mix\.(?:exs|lock)$|config\/(?:config|prod|runtime)\.exs$|scripts\/production_seed\.sh$|(?:priv|lib|assets|rel)\/)/.test(
    p,
  )

/** 按受信基线的领域输入闭包选择；未知或缺证输入全量。 */
export function classify(changes, { trusted = true, forceFull = false } = {}) {
  const paths = changes.flatMap((c) => c.paths)
  const full = (reason) => ({
    mode: 'full',
    domains: all(reason),
    buildTargets: [...buildApplications],
    graphqlRuntime: true,
  })
  if (!trusted || forceFull || !paths.length)
    return full(
      !trusted ? 'baseline-policy-missing' : forceFull ? 'explicit-full' : 'empty-change-evidence',
    )
  if (paths.some(policyInput)) return full('shared-policy-or-toolchain-input')
  let graphqlRuntime = false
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
      continue
    }
    if (/^backend\/api\/(?:dev|scripts)\//.test(p)) {
      graphqlRuntime = true
      select('backend', 'browser', 'e2e', 'performance')
      continue
    }
    if (
      /^backend\/api\/(?:lib|config|priv|assets|rel)\//.test(p) ||
      /^backend\/api\/(?:mix\.(?:exs|lock)|Dockerfile|\.dockerignore)$/.test(p)
    ) {
      graphqlRuntime = true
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
  return {
    mode: 'selected',
    graphqlRuntime,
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
}) {
  if (![base, head, execution, tree, mergeBase].every((s) => sha.test(s)))
    throw new Error('Plan requires exact commit/tree identities')
  const plan = {
    schema: 1,
    base,
    head,
    execution,
    tree,
    mergeBase,
    policy,
    changes,
    ...classify(changes, { trusted, forceFull }),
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
  if (typeof plan.graphqlRuntime !== 'boolean') throw new Error('Invalid GraphQL execution scope')
  if (
    plan.mode === 'selected' &&
    (JSON.stringify(plan.domains) !== JSON.stringify(classify(plan.changes).domains) ||
      JSON.stringify(plan.buildTargets) !== JSON.stringify(classify(plan.changes).buildTargets) ||
      plan.graphqlRuntime !== classify(plan.changes).graphqlRuntime)
  )
    throw new Error('Selection is not authorized by policy')
  if (!['full', 'selected'].includes(plan.mode)) throw new Error('Invalid coverage mode')
  if (
    !plan.domains.documentation.selected ||
    (plan.mode === 'full' &&
      (Object.values(plan.domains).some((v) => !v.selected) ||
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
    let releaseBoundary = false
    try {
      releaseBoundary = releaseBoundaryKnown(git('show', `${base}:backend/api/Dockerfile`))
    } catch {
      /* 基线缺证时全量。 */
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
    const plan = makePlan({
      base,
      head,
      execution,
      tree,
      mergeBase,
      changes,
      trusted: mode !== 'bootstrap',
      forceFull: mode === 'full' || !releaseBoundary,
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
