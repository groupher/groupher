import { readFileSync, renameSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { openLocalEnvironment } from '../../scenarios/support/environment/local.ts'
import { assertNoResidualRuns } from '../../scenarios/support/environment/recovery.ts'
import { createPlan } from './select.mjs'
import { runPlan } from './run.mjs'
import { summarizeSystem } from './summary.mjs'
import { root } from './validate.mjs'

export function hubScenarioRunner(instance) {
  const frozen = new WeakMap()
  return {
    async preview(ids) {
      const plan = createPlan({ head: 'HEAD', ids, files: [], checks: ['system'] })
      const tasks = Object.values(plan.selected.system ?? {})
      const owners = new Set(tasks.flatMap((task) => task.owners))
      if (
        !tasks.length ||
        plan.systemGaps?.length ||
        ids.some((id) => !owners.has(id)) ||
        tasks.some((task) => task.environment !== 'local')
      )
        throw new Error('所选范围没有完整的本地 System 合同')
      const environment = await openLocalEnvironment(root, plan.candidate)
      if (environment.instanceId !== instance) throw new Error('System 受管实例不匹配')
      await assertNoResidualRuns(environment)
      const preview = {
        plan: plan.id,
        candidate: plan.candidate,
        keys: tasks.map((task) => task.key),
      }
      frozen.set(preview, plan)
      return preview
    },
    async execute(preview, signal) {
      const plan = frozen.get(preview)
      if (!plan) throw new Error('缺少执行预览')
      const output = await runPlan(plan, {
        side: 'candidate',
        check: ['system'],
        control: { instance, signal },
      })
      const reports = preview.keys.map((key) =>
        JSON.parse(readFileSync(join(output, 'system', key, 'report.json'), 'utf8')),
      )
      const summary = summarizeSystem(plan, reports, {
        workflow: 'local',
        run: 'local',
        attempt: '1',
        job: 'system',
      })
      const file = join(output, 'summary.json')
      writeFileSync(file + '.tmp', JSON.stringify(summary, null, 2))
      renameSync(file + '.tmp', file)
      const cleanup = reports.some((report) => report.cleanup === 'pending')
        ? 'pending'
        : reports.every((report) => report.cleanup === 'cleaned' || report.blocked)
          ? 'cleaned'
          : 'unconfirmed'
      return { passed: summary.passed, cleanup }
    },
  }
}
