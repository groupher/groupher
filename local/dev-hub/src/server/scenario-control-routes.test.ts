import assert from 'node:assert/strict'
import test from 'node:test'
import { setImmediate } from 'node:timers/promises'
import { scenarioControlRoutes } from './scenario-control-routes.ts'
import { ScenarioRunControl } from './scenario-run-control.ts'

test('仅允许受管实例发起、查看及取消，同一预览只能提交一次', async () => {
  const origin = 'http://localhost:4310'
  const instance = 'fixture'
  let finish!: (value: { passed: boolean; cleanup: 'pending' }) => void
  const pending = new Promise<{ passed: boolean; cleanup: 'pending' }>((resolve) => {
    finish = resolve
  })
  const control = new ScenarioRunControl({
    preview: async (ids) => ({ plan: 'fixed', candidate: 'head', keys: ids }),
    execute: async (_, _signal, progress) => {
      progress(1)
      return pending
    },
  })
  const routes = scenarioControlRoutes(instance, new Set([origin]), control)
  const headers = {
    Origin: origin,
    'x-groupher-instance-id': instance,
    'Content-Type': 'application/json',
  }
  const preview = (override = {}) =>
    routes.request('/preview', {
      method: 'POST',
      headers: { ...headers, ...override },
      body: JSON.stringify({ ids: ['post.upvote'] }),
    })
  assert.equal((await preview({ Origin: 'https://elsewhere.test' })).status, 403)
  assert.equal((await preview({ 'x-groupher-instance-id': 'wrong' })).status, 403)
  assert.equal((await preview({ Origin: '' })).status, 403)
  assert.equal(
    (
      await scenarioControlRoutes(undefined, new Set([origin]), undefined).request('/preview', {
        method: 'POST',
        headers,
      })
    ).status,
    403,
  )
  const id = (await (await preview()).json()).id
  const request = (path: string, options = headers) =>
    routes.request('/' + id + path, {
      method: path ? 'POST' : 'GET',
      headers: options,
    })
  const attempts = await Promise.all([request('/start'), request('/start')])
  assert.deepEqual(attempts.map((result) => result.status).sort(), [202, 409])
  assert.equal((await request('', { ...headers, 'x-groupher-instance-id': 'wrong' })).status, 403)
  assert.equal((await routes.request('/missing', { headers })).status, 404)
  assert.equal((await (await request('/cancel')).json()).phase, 'cancelling')
  finish({ passed: false, cleanup: 'pending' })
  await setImmediate()
  assert.deepEqual(await (await request('')).json(), {
    id,
    plan: 'fixed',
    phase: 'cancelled',
    cleanup: 'pending',
    completed: 1,
    total: 1,
  })
})
