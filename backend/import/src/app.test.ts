import assert from 'node:assert/strict'

import { test } from 'vitest'

import { createApp as createImportApp } from './app'

const environment = {}

const userToken = `header.${Buffer.from(JSON.stringify({ sub: '42' })).toString('base64url')}.signature`
const userRef = 'user:test-subject'

const serviceTokenVerifier = {
  verify: async (_token: string, scope: string) => ({
    audience: 'import:internal-api',
    scopes: new Set([scope]),
    subject: 'service:workspace',
    tokenId: 'test-token',
  }),
}

const createApp = (options: Parameters<typeof createImportApp>[0] = {}) =>
  createImportApp({
    environment,
    resolveDelegationSubject: async () => 'user:test-subject',
    serviceTokenVerifier,
    ...options,
  })

test('health response identifies the import service', async () => {
  const app = createApp({ environment })
  const response = await app.request('/health')

  assert.equal(response.status, 200)
  assert.equal((await response.json()).service, 'import')
})

test('health response uses the explicit Worker environment binding', async () => {
  const app = createApp({ environment: { ...environment, ENVIRONMENT: 'development' } })
  const response = await app.request('/health')

  assert.equal((await response.json()).environment, 'development')
})

test('single-document import route requires service and delegated user authentication', async () => {
  const calls: unknown[] = []
  const app = createApp({
    handlers: {
      importDocument: async (_request, options) => {
        calls.push(options)
        return Response.json({ ok: true })
      },
    },
  })

  assert.equal((await app.request('/api/artiment/import', { method: 'POST' })).status, 401)
  const response = await app.request('/api/artiment/import', {
    body: JSON.stringify({ source: 'documentation-url', url: 'https://docs.example/test' }),
    headers: {
      Authorization: 'Bearer workspace-service-token',
      'Content-Type': 'application/json',
      'X-Groupher-User-Authorization': `Bearer ${userToken}`,
    },
    method: 'POST',
  })

  assert.equal(response.status, 200)
  assert.deepEqual(calls, [
    {
      backendToken: userToken,
      serviceSubject: 'service:workspace',
      userRef,
    },
  ])
})

test('dispatch accepts only a Phoenix service token and never requires a delegated user', async () => {
  const calls: string[] = []
  const app = createApp({
    dispatchTokenVerifier: {
      verify: async (token, scope) => {
        assert.equal(scope, 'import:dispatch')
        return {
          audience: 'worker:import-api',
          scopes: new Set([scope]),
          subject: token,
          tokenId: 'test-token',
        }
      },
    },
    handlers: {
      dispatch: async (_request, operation) => {
        calls.push(operation)
        return Response.json({ instanceId: 'import-1' })
      },
    },
  })
  const post = (headers: Record<string, string>) =>
    app.request('/internal/import/dispatch', { method: 'POST', headers })
  assert.equal((await post({})).status, 401)
  assert.equal((await post({ Authorization: 'Bearer service:workspace' })).status, 401)
  const headers = { Authorization: 'Bearer service:phoenix' }
  assert.equal(
    (await post({ ...headers, 'X-Groupher-User-Authorization': 'Bearer user' })).status,
    401,
  )
  assert.equal((await post(headers)).status, 200)
  assert.equal((await app.request('/internal/import/status', { method: 'POST' })).status, 401)
  assert.equal(
    (await app.request('/internal/import/status', { method: 'POST', headers })).status,
    200,
  )
  assert.deepEqual(calls, ['dispatch', 'status'])
})

test('old public preview and apply handlers cannot dispatch work', async () => {
  const app = createApp()
  for (const path of ['/api/docs/import/previews', '/api/docs/import/previews/prv_1/apply']) {
    assert.equal((await app.request(path, { method: 'POST' })).status, 404)
  }
})

test('Office import rejects the retired subject and unstable user credentials', async () => {
  const input = {
    method: 'POST',
    headers: {
      Authorization: 'Bearer workspace-service-token',
      'X-Groupher-User-Authorization': 'Bearer any-token',
    },
  }
  const retired = createApp({
    serviceTokenVerifier: {
      verify: async (token, scope) => ({
        ...(await serviceTokenVerifier.verify(token, scope)),
        subject: 'service:dash',
      }),
    },
  })
  assert.equal((await retired.request('/api/artiment/import', input)).status, 403)
  const missing = createApp({ resolveDelegationSubject: async () => null })
  assert.equal((await missing.request('/api/artiment/import', input)).status, 401)
})

test('archive upload forwards only the authenticated delegation credential', async () => {
  const received: string[] = []
  const app = createApp({
    handlers: {
      uploadArchive: async (_request, token) => {
        received.push(token)
        return Response.json({ ok: true })
      },
    },
  })
  const path =
    '/api/docs/import/archives?communityRef=cm_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa&sourceKey=manual'
  const request = { method: 'POST', headers: { Authorization: 'Bearer workspace-service-token' } }
  assert.equal((await app.request(path, request)).status, 401)
  const response = await app.request(path, {
    ...request,
    headers: {
      ...request.headers,
      'X-Groupher-User-Authorization': 'Bearer ' + userToken,
      'x-groupher-user-ref': 'spoofed',
    },
  })
  assert.equal(response.status, 200)
  assert.equal(response.headers.get('cache-control'), 'private, no-store')
  assert.deepEqual(received, [userToken])
})

test('package files and Plan snapshots reject browser credentials', async () => {
  const app = createApp({ dispatchTokenVerifier: serviceTokenVerifier })
  for (const path of ['package-file', 'difference-body', 'preview', 'export']) {
    const response = await app.request('/internal/import/' + path, {
      method: 'POST',
      headers: { Authorization: 'Bearer workspace-service-token' },
    })
    assert.equal(response.status, 401)
  }
})

test('only Phoenix service identity may request ZIP generation', async () => {
  const app = createApp({
    dispatchTokenVerifier: {
      verify: async (token, scope) => ({
        audience: 'worker:import-api',
        subject: token,
        tokenId: 'test',
        scopes: new Set([scope]),
      }),
    },
    handlers: {
      exportDocs: async (request) =>
        new Response(await request.arrayBuffer(), {
          headers: { 'content-type': 'application/zip' },
        }),
    },
  })
  const path = '/internal/import/export'
  const headers = { Authorization: 'Bearer service:phoenix' }
  const input = { method: 'POST', body: 'archive', headers }
  assert.equal((await app.request(path, { ...input, headers: {} })).status, 401)
  assert.equal(
    (
      await app.request(path, {
        ...input,
        headers: {
          ...headers,
          'X-Groupher-User-Authorization': 'Bearer user',
        },
      })
    ).status,
    401,
  )
  const response = await app.request(path, input)
  assert.equal(response.status, 200)
  assert.equal(response.headers.get('content-type'), 'application/zip')
  assert.equal(response.headers.get('cache-control'), 'private, no-store')
  assert.equal(await response.text(), 'archive')
})
