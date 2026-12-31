import { adaptNative, commentNativeFixture } from './native.mjs'
import { expandSelection, freezePlan } from './plan.mjs'
import { publishAttempt, readAttempt } from './snapshot.mjs'

/** 离线固定样本。发现清单在读取原生结果前冻结，候选策略不改变实际采用范围。 */
export function replayComment(store, { planOnly = false } = {}) {
  const { input, rawReports, context } = commentNativeFixture()
  for (const p of input.producers) {
    const keys = p.items.map((item) => item.key)
    p.selection = expandSelection(keys, keys, keys)
  }
  const plan = freezePlan(input)
  const bind = store.create(plan, { initiator: 'cli', label: '评论分页固定样本' })
  if (planOnly) return { plan, snapshot: readAttempt(store, bind, { current: plan }) }
  for (const [i, p] of plan.producers.entries()) {
    const { producerId } = p
    const base = { ...bind, producerId, planned: p.items.length }
    store.append(bind, { ...base, at: Date.now(), sequence: 1, phase: 'start', completed: 0 })
    const report = { ...bind, ...adaptNative(p, rawReports[i], context) }
    store.append(bind, {
      ...base,
      at: Date.now(),
      sequence: 2,
      phase: 'finish',
      completed: report.records.length,
    })
    publishAttempt(store, bind, {
      reports: [report],
      observations: [{ producerId, coverage: 'immutable', version: plan }],
      current: plan,
    })
  }
  publishAttempt(store, bind, { state: 'finished', current: plan })
  return { plan, snapshot: readAttempt(store, bind, { current: plan }) }
}
