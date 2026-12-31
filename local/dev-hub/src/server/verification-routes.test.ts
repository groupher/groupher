import assert from 'node:assert/strict'
import { mkdtemp, realpath, readdir, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

import { Hono } from 'hono'

import { createControlOnlyApp } from './control-only.ts'
import { verificationRoutes } from './verification-routes.ts'

test('无归档时只读查询不建目录，拒绝越权参数和写请求，不影响其他路由', async (t) => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'verification-routes-')))
  t.after(() => rm(root, { recursive: true, force: true }))
  const app = new Hono()
  app.route('/api', verificationRoutes(root))
  app.post('/api/other', (c) => c.text('ok'))
  const response = await app.request('/api/verifications')
  assert.equal(response.status, 200)
  assert.equal(response.headers.get('cache-control'), 'no-store')
  assert.deepEqual(((await response.json()) as { runs: unknown[] }).runs, [])
  assert.deepEqual(await readdir(root), [])
  for (const path of [
    '/api/verifications?root=other',
    '/api/verifications/a/1',
    '/api/verifications/00000000-0000-4000-8000-000000000000/01',
    '/api/verification-dependencies?root=other',
  ])
    assert.equal((await app.request(path)).status, 400)
  assert.equal((await app.request('/api/verifications', { method: 'POST' })).status, 405)
  assert.equal((await app.request('/api/other', { method: 'POST' })).status, 200)
})

test('控制面仅开放验证读取，保留来源、实例与 System 边界', async () => {
  const apiOrigin = 'http://127.0.0.1:4312'
  const app = createControlOnlyApp(
    {
      apiOrigin,
      repoRoot: '/absent',
      role: 'secondary',
      mode: 'control-only',
      apiVersion: 1,
      instanceId: 'fixture',
    },
    () => assert.fail(),
  )
  const call = (path: string, method = 'GET', origin = apiOrigin) =>
    app.request(apiOrigin + path, {
      method,
      headers: { host: '127.0.0.1:4312', origin, 'x-groupher-instance-id': 'fixture' },
    })
  for (const path of [
    '/api/scenarios/control/preview',
    '/api/scenarios',
    '/assets/private.js',
    '/api/verifications/other/1',
    '/api/services/workspace/config',
  ])
    assert.equal((await call(path)).status, 403)
  assert.equal((await call('/api/verifications', 'POST')).status, 403)
  assert.equal((await call('/api/verifications', 'GET', 'https://example.com')).status, 403)
  assert.equal((await call('/verification', 'GET', 'https://example.com')).status, 403)
})
