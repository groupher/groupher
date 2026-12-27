import { readFileSync } from 'node:fs'
import { parseArgs } from 'node:util'

import { recoverLocalCase } from '../../scenarios/support/environment/runner.ts'
import { assertCleanWorkspace, digest, workingRevision } from './select.mjs'
import { root } from './validate.mjs'

/** 只回收固定计划中的受管执行键，复核本地工作区及原始运行归属。 */
export async function recoverScenario(plan, key, run, recover = recoverLocalCase) {
  const { id, ...payload } = plan
  if (plan.version !== 1 || digest(payload) !== id) throw new Error('System 恢复计划摘要不符')
  const unit = plan.selected?.system?.[key]
  if (
    !unit ||
    !['local', 'github'].includes(unit.environment) ||
    unit.key !== key ||
    !Array.isArray(unit.seedUsers)
  )
    throw new Error('System 恢复目标不符')
  if (plan.revision === plan.candidate) assertCleanWorkspace()
  else if (workingRevision() !== plan.revision) throw new Error('System 恢复工作区不符')
  await recover(root, plan, unit, run)
}

if (import.meta.main) {
  const { values } = parseArgs({
    options: { plan: { type: 'string' }, key: { type: 'string' }, run: { type: 'string' } },
  })
  try {
    await recoverScenario(JSON.parse(readFileSync(values.plan, 'utf8')), values.key, values.run)
    console.log('System 本轮回收完成')
  } catch {
    console.error('System 回收未完成，请核对计划、环境、进程组和 Seed 预览')
    process.exitCode = 1
  }
}
