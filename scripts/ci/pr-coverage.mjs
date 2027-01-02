#!/usr/bin/env node
import { readdirSync, readFileSync, writeFileSync, realpathSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

import { verifyPlan, domains } from './pr-plan.mjs'

export const jobMapping = {
  documentation: ['documentation'],
  backend: ['backend'],
  performance: ['performance'],
  release: ['release'],
  frontend: ['frontend'],
  vitest: ['vitest'],
  browser: ['browser'],
  e2e: ['e2e'],
  builds: ['build-apply', 'build-community', 'build-landing', 'build-workspace', 'build-press'],
  workers: ['build-apply', 'build-community', 'build-landing', 'build-workspace', 'build-press'],
  graphql: ['graphql'],
  health: ['health'],
  route: ['route'],
  devhub: ['devhub'],
  icons: ['icons'],
  edge: ['edge'],
  apiworker: ['apiworker'],
  assets: ['assets'],
  status: ['status'],
  iconsrelease: ['iconsrelease'],
  typecheck: ['typecheck'],
}
/** 逐目标核销与 planner 同一份清单，不把全量成功套到局部执行。 */
export function receiptRequirements(plan) {
  return {
    frontend: plan.targets.frontend.map((t) => ['frontend', t, ['lint', 'format:check', 'type-check']]),
    route: ['route-contract', 'edge-router'].map((t) => ['route', t, ['lint', 'type-check', 'test']]),
    builds: plan.buildTargets.map((t) => ['builds', t, t === 'press' ? ['build'] : ['build', 'worker-dry-run']]),
    vitest: [['vitest', 'full-suite', ['verify']]],
    browser: [['browser', 'full-suite', ['summary']]],
    e2e: [['e2e', 'critical', plan.targets.e2e]],
    backend: [['backend', null, []]],
    performance: [['performance', null, []]],
    release: [['release', null, []]],
  }
}

/** 领域结果与执行收据分别核销；失败、取消、缺失和重复不可转换成不涉及。 */
export function auditCoverage(plan, needs, receipts, identity) {
  verifyPlan(plan)
  const errors = []
  const required = receiptRequirements(plan)
  if (
    needs.plan?.result !== 'success' ||
    plan.id !== identity.planId ||
    plan.execution !== identity.execution ||
    plan.head !== identity.head ||
    plan.base !== identity.base
  )
    errors.push('missing-or-stale-plan')
  for (const [job, selected] of [
    ['prepare-dev', plan.targets.backendCapabilities.includes('validate') || plan.domains.browser.selected || plan.graphqlSchema],
    ['prepare-test', plan.domains.backend.selected || plan.graphqlRuntime],
  ]) if (needs[job]?.result !== (selected ? 'success' : 'skipped'))
    errors.push(`${job}: ${needs[job]?.result ?? 'missing'}`)
  for (const [job, selected] of [
    ['prepare-dev-db', plan.domains.browser.selected],
    ['backend-dev', plan.targets.backendCapabilities.includes('validate')],
    ['backend-test', plan.targets.backendCapabilities.includes('native')],
    ['backend-contracts', plan.targets.backendCapabilities.includes('contracts')],
    ['browser-plan', plan.domains.browser.selected],
    ['browser-execution', plan.domains.browser.selected],
    ['graphql-schema', plan.graphqlSchema],
    ['graphql-replay', plan.graphqlRuntime],
    ['graphql-operations', plan.domains.graphql.selected],
  ]) if (needs[job]?.result !== (selected ? 'success' : 'skipped'))
    errors.push(`${job}: ${needs[job]?.result ?? 'missing'}`)
  for (const domain of domains) {
    const selection = plan.domains[domain]
    const selected = ['builds', 'workers'].includes(domain)
      ? plan.domains.builds.selected || plan.domains.workers.selected
      : selection.selected
    for (const job of jobMapping[domain])
      if (
        needs[job]?.result !==
        (selected &&
        (!['builds', 'workers'].includes(domain) ||
          plan.buildTargets.includes(job.replace('build-', '')))
          ? 'success'
          : 'skipped')
      )
        errors.push(`${job}: ${needs[job]?.result ?? 'missing'}`)
    if (!selected) continue
    for (const [receiptDomain, target, commands] of required[domain] || []) {
      if (domain === 'builds' && !plan.buildTargets.includes(target)) continue
      const matches = receipts.filter(
        (r) => r.domain === receiptDomain && (target === null || r.target === target),
      )
      if (matches.length !== 1) {
        errors.push(`${receiptDomain}/${target}: missing-or-duplicate-receipt`)
        continue
      }
      const r = matches[0]
      if (
        r.planId !== plan.id ||
        r.execution !== plan.execution ||
        r.head !== plan.head ||
        (identity.run &&
          (String(r.run) !== String(identity.run) ||
            !Number.isSafeInteger(Number(r.attempt)) ||
            Number(r.attempt) < 1 ||
            Number(r.attempt) > Number(identity.attempt)))
      )
        errors.push(`${receiptDomain}/${target}: revision-drift`)
      if (r.actualRevision && r.actualRevision !== plan.execution)
        errors.push(`${receiptDomain}/${target}: actual-checkout-drift`)
      for (const command of commands) {
        const value = Array.isArray(r.commands)
          ? r.commands.filter((c) => c.command === command)
          : Object.hasOwn(r.commands || {}, command)
            ? [{ status: r.commands[command] }]
            : []
        if (value.length !== 1 || ![0, 'success'].includes(value[0].status))
          errors.push(`${receiptDomain}/${target}/${command}: missing-or-failed-command`)
      }
      if (
        domain === 'backend' &&
        (!r.files?.length || !r.shards?.length || new Set(r.files).size !== r.files.length)
      )
        errors.push('backend: missing-native-file-identities')
      if (
        domain === 'performance' &&
        (r.measuredExecution !== plan.head ||
          (identity.attempt && String(r.attempt) !== String(identity.attempt)))
      )
        errors.push('performance: measurement-revision-drift')
      if (domain === 'backend' && (r.ciScope !== 'test' ||
          JSON.stringify(r.capabilities) !== JSON.stringify(plan.targets.backendCapabilities.filter((cap) => ['native','integration','search'].includes(cap)))))
        errors.push('backend: actual-capability-coverage-drift')
      if (domain === 'backend' && !plan.backendFiles.includes('full-suite') &&
          JSON.stringify([...(r.files || [])].sort()) !== JSON.stringify([...plan.backendFiles].sort()))
        errors.push('backend: selected-file-coverage-drift')
      if (['vitest', 'browser'].includes(domain)) {
        const expected = plan.targets[domain]
        const selection = r.selection
        if (!selection || !Array.isArray(selection.files) || !selection.files.length ||
            new Set(selection.files).size !== selection.files.length ||
            JSON.stringify(selection.planTargets) !== JSON.stringify(expected) ||
            selection.scope !== (expected.includes('full-suite') ? 'full-suite' : 'files'))
          errors.push(`${domain}: missing-or-drifted-execution-identities`)
        else if (!expected.includes('full-suite') &&
            JSON.stringify([...selection.files].sort()) !== JSON.stringify([...expected].sort()))
          errors.push(`${domain}: selected-file-coverage-drift`)
        if (domain === 'vitest' && plan.frontendEvidence?.nativeInventoryDigest && selection?.nativeInventoryDigest !== plan.frontendEvidence.nativeInventoryDigest)
          errors.push('vitest: native-inventory-coverage-drift')
      }
      if (domain === 'e2e') {
        const actual = Object.entries(r.commands || {}).filter(([, v]) => v === 'success').map(([k]) => k).sort()
        if (JSON.stringify(actual) !== JSON.stringify([...plan.targets.e2e].sort()))
          errors.push('e2e: selected-target-coverage-drift')
      }
      if (domain === 'release' && !r.commands?.length)
        errors.push('release: missing-command-identities')
    }
  }
  for (const r of receipts) {
    if (r.domain && (!r.planId || r.planId !== plan.id))
      errors.push(`${r.domain}: foreign-plan-receipt`)
    if (r.domain && (!plan.domains[r.domain]?.selected ||
        (required[r.domain] && !required[r.domain].some(([, target]) => target === null || target === r.target))))
      errors.push(`${r.domain}/${r.target}: unplanned-receipt`)
  }
  return {
    schema: 1,
    planId: plan.id,
    execution: plan.execution,
    head: plan.head,
    tree: plan.tree,
    domains: plan.domains,
    results: Object.fromEntries(Object.entries(needs).map(([k, v]) => [k, v.result])),
    receiptCount: receipts.length,
    errors,
    success: errors.length === 0,
  }
}

function receiptFiles(root) {
  return readdirSync(root, { withFileTypes: true }).flatMap((f) =>
    f.isDirectory()
      ? receiptFiles(join(root, f.name))
      : f.name.endsWith('.json')
        ? [join(root, f.name)]
        : [],
  )
}
if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [planFile, receiptDir, out] = process.argv.slice(2)
  const plan = JSON.parse(readFileSync(planFile))
  const receipts = receiptFiles(receiptDir)
    .map((f) => JSON.parse(readFileSync(f)))
    .filter((r) => r?.domain)
  const result = auditCoverage(plan, JSON.parse(process.env.RESULTS), receipts, {
    planId: process.env.PLAN_ID,
    execution: process.env.EXECUTION,
    head: process.env.HEAD,
    base: process.env.BASE,
    run: process.env.GITHUB_RUN_ID,
    attempt: process.env.GITHUB_RUN_ATTEMPT,
  })
  writeFileSync(out, JSON.stringify(result, null, 2) + '\n')
  console.log(JSON.stringify(result))
  if (!result.success) process.exitCode = 1
}
