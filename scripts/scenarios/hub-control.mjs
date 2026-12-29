import { openLocalEnvironment } from '../../scenarios/support/environment/local.ts'
import { assertNoResidualRuns } from '../../scenarios/support/environment/recovery.ts'
import { createPlan } from './select.mjs'
import { runScenarioSupervisor } from './hub-supervisor.mjs'
import { root } from './validate.mjs'

/** 核验本地计划与实例，并委托独立监督进程执行本轮。 */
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
    async execute(preview, signal, progress) {
      const plan = frozen.get(preview)
      if (!plan) throw new Error('缺少执行预览')
      return runScenarioSupervisor({ plan, keys: preview.keys, instance }, signal, { progress })
    },
  }
}
