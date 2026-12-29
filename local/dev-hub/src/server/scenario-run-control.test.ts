import assert from 'node:assert/strict'
import test from 'node:test'
import { setImmediate } from 'node:timers/promises'
import { ScenarioRunControl } from './scenario-run-control.ts'

test('预览一次性绑定 Hub 身份，取消未退出前拒绝新运行', async () => {
  let finish!: (result: { passed: boolean; cleanup: 'cleaned' }) => void
  const deferred = new Promise<{ passed: boolean; cleanup: 'cleaned' }>((resolve) => {
    finish = resolve
  })
  let signal: AbortSignal | undefined
  const control = new ScenarioRunControl({
    preview: async (ids) => ({ plan: ids.join(','), candidate: 'candidate', keys: ids }),
    execute: async (_, observed) => {
      signal = observed
      return deferred
    },
  })
  const first = await control.preview('hub', ['post.upvote'])
  assert.throws(() => control.start('other', first.id), /失效/)
  assert.equal(control.start('hub', first.id).phase, 'running')
  assert.throws(() => control.start('hub', first.id), /失效/)
  const second = await control.preview('hub', ['post.upvote'])
  assert.throws(() => control.start('hub', second.id), /已有/)
  assert.throws(() => control.cancel('other', first.id), /不匹配/)
  assert.equal(control.cancel('hub', first.id).phase, 'cancelling')
  assert.equal(signal?.aborted, true)
  assert.throws(() => control.start('hub', second.id), /已有/)
  finish({ passed: false, cleanup: 'cleaned' })
  await setImmediate()
  assert.deepEqual(control.status('hub', first.id), {
    id: first.id,
    plan: first.plan,
    phase: 'cancelled',
    cleanup: 'cleaned',
    completed: 0,
    total: 1,
  })
  assert.equal(control.start('hub', second.id).phase, 'running')
})

test('提交后计划改变时拒绝执行，原始异常不进入回执', async () => {
  let plan = 'first'
  const control = new ScenarioRunControl({
    preview: async (ids) => ({ plan, candidate: 'candidate', keys: ids }),
    execute: async () => {
      throw new Error('private details')
    },
  })
  const preview = await control.preview('hub', ['post.upvote'])
  plan = 'second'
  control.start('hub', preview.id)
  await setImmediate()
  assert.equal(control.status('hub', preview.id).phase, 'failed')
  assert.equal(JSON.stringify(control.status('hub', preview.id)).includes('private details'), false)
})
