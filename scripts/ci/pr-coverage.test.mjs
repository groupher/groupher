import assert from 'node:assert/strict'
import test from 'node:test'
import { auditCoverage, jobMapping } from './pr-coverage.mjs'
import { makePlan } from './pr-plan.mjs'

const sha = (c) => c.repeat(40)
const plan = makePlan({
  base: sha('a'), head: sha('b'), execution: sha('c'), tree: sha('d'),
  mergeBase: sha('a'), policy: sha('a'), mode: 'full', changes: [],
})
const identity = { planId: plan.id, execution: plan.execution, head: plan.head, base: plan.base }
const needs = Object.fromEntries([
  ['plan', { result: 'success' }],
  ...Object.values(jobMapping).flatMap((jobs) => jobs.map((job) => [job, { result: 'success' }])),
])
const receipt = {
  domain: 'builds', target: 'community', planId: plan.id,
  execution: plan.execution, head: plan.head, actualRevision: plan.execution,
  commands: { build: 'success', 'worker-dry-run': 'success' },
}
const audit = (receipts, results = needs) => auditCoverage(plan, results, receipts, identity)

test('Community 构建必须实际检出 execution；head、陌生版本与缺证均拒绝', () => {
  assert.ok(!audit([receipt]).errors.includes('builds/community: actual-checkout-drift'))
  for (const actualRevision of [plan.head, sha('f'), undefined])
    assert.ok(audit([{ ...receipt, actualRevision }]).errors.includes('builds/community: actual-checkout-drift'))
})

test('构建命令失败、重复收据及逻辑身份漂移仍拒绝', () => {
  assert.ok(audit([{ ...receipt, commands: { build: 'success' } }]).errors.includes('builds/community/worker-dry-run: missing-or-failed-command'))
  assert.ok(audit([receipt, receipt]).errors.includes('builds/community: missing-or-duplicate-receipt'))
  assert.ok(audit([{ ...receipt, execution: plan.head }]).errors.includes('builds/community: revision-drift'))
})
