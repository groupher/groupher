import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import path from 'node:path'

import { afterEach, describe, expect, it, vi } from 'vitest'

import { createApp } from './app'
import { signPayload } from './capability'

const allowedOrigin = 'http://ws.groupher.localhost:3103'
const localEnvironment = {
  ASSETS_HUB_CAPABILITY_SECRET: 'test-capability-secret',
  ASSETS_HUB_RUNTIME: 'local',
  PHOENIX_GRAPHQL_ENDPOINT: 'http://127.0.0.1:4001/graphql',
  SERVICE_AUTH_CLIENT_ID: 'assets-hub-test',
  SERVICE_AUTH_CLIENT_SECRET: 'test-secret',
  SERVICE_AUTH_ISSUER: 'http://auth.groupher.localhost:3004',
  SERVICE_AUTH_JWKS_URL: 'http://auth.groupher.localhost:3004/.well-known/jwks.json',
  SERVICE_AUTH_TOKEN_ENDPOINT: 'http://auth.groupher.localhost:3004/oauth2/token',
}

it('rejects production requests configured with the local asset provider', () => {
  expect(() => createApp({ environment: { ...localEnvironment, NODE_ENV: 'production' } })).toThrow(
    'ASSETS_HUB_RUNTIME=local is unavailable in production.',
  )
})

const preflight = (path: string, method: string, origin = allowedOrigin) =>
  createApp({ environment: localEnvironment }).request(path, {
    headers: {
      'access-control-request-headers': 'content-type',
      'access-control-request-method': method,
      origin,
    },
    method: 'OPTIONS',
  })

const base64Url = (bytes: Uint8Array) => Buffer.from(bytes).toString('base64url')
const base64UrlJson = (value: unknown) => Buffer.from(JSON.stringify(value)).toString('base64url')

const serviceToken = async (scope = 'assets:object:delete') => {
  const keyPair = await crypto.subtle.generateKey(
    {
      hash: 'SHA-256',
      name: 'RSASSA-PKCS1-v1_5',
      modulusLength: 2048,
      publicExponent: new Uint8Array([1, 0, 1]),
    },
    true,
    ['sign', 'verify'],
  )
  const jwk = await crypto.subtle.exportKey('jwk', keyPair.publicKey)
  const issuedAt = Math.floor(Date.now() / 1_000)
  const header = base64UrlJson({
    alg: 'RS256',
    kid: 'assets-hub-app-test',
    typ: 'service_access+jwt',
  })
  const payload = base64UrlJson({
    aud: 'assets-hub:internal-api',
    exp: issuedAt + 600,
    iat: issuedAt,
    iss: localEnvironment.SERVICE_AUTH_ISSUER,
    jti: `test-${crypto.randomUUID()}`,
    scope,
    sub: 'service:phoenix',
  })
  const signature = await crypto.subtle.sign(
    'RSASSA-PKCS1-v1_5',
    keyPair.privateKey,
    new TextEncoder().encode(`${header}.${payload}`),
  )

  return {
    jwks: { keys: [{ ...jwk, alg: 'RS256', kid: 'assets-hub-app-test', use: 'sig' }] },
    token: `${header}.${payload}.${base64Url(new Uint8Array(signature))}`,
  }
}

it('denies a private image request with an unrelated service scope', async () => {
  const fixture = await serviceToken('assets:docs:get')
  vi.stubGlobal(
    'fetch',
    vi.fn(async () => Response.json(fixture.jwks)),
  )
  const app = createApp({
    environment: {
      ...localEnvironment,
      SERVICE_AUTH_JWKS_URL: 'http://docs-image-auth.test/.well-known/jwks.json',
    },
  })
  const url = '/internal/assets/docs-import/' + crypto.randomUUID()
  const headers = { authorization: `Bearer ${fixture.token}`, 'content-type': 'image/png' }

  expect((await app.request(url, { method: 'GET', headers })).status).toBe(400)
  for (const method of ['PUT', 'DELETE']) {
    expect((await app.request(url, { method, headers })).status).toBe(403)
  }
})

afterEach(() => {
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe('local Assets Hub HTTP boundary', () => {
  it('accepts Community preflight for author replacements', async () => {
    const origin = 'https://community.groupher.localhost'
    for (const [path, method] of [
      ['/uploads', 'POST'],
      ['/local/uploads/edit-file', 'PUT'],
      ['/uploads/edit-file/finalize', 'POST'],
    ]) {
      const response = await preflight(path, method, origin)
      expect(response.status).toBe(204)
      expect(response.headers.get('access-control-allow-origin')).toBe(origin)
    }
  })

  it.each([
    ['/generated-batches', 'POST'],
    ['/local/uploads/upload-1', 'PUT'],
    ['/a/asset-1/original', 'GET'],
  ])('allows configured browser preflight for %s', async (path, method) => {
    const response = await preflight(path, method)

    expect(response.status).toBe(204)
    expect(response.headers.get('access-control-allow-origin')).toBe(allowedOrigin)
    expect(response.headers.get('access-control-allow-methods')).toContain(method)
  })

  it('presigns local storage on the configured HTTPS host, not the internal HTTP transport', async () => {
    const directory = await mkdtemp(path.join(tmpdir(), 'assets-hub-presign-'))
    try {
      const environment = {
        ...localEnvironment,
        DEV_HUB_MANAGED_ENVIRONMENT: 'true',
        DEV_HUB_PUBLIC_ROOT: 'groupher-workspace.localhost',
        ASSETS_HUB_LOCAL_STORAGE_DIR: directory,
      }
      const capability = signPayload(
        {
          purpose: 'asset.upload',
          allowedMimeTypes: ['image/png'],
          canonicalUrl: 'https://assets.groupher-workspace.localhost/a/asset-test/original',
          declaredFilename: 'test.png',
          declaredMimeType: 'image/png',
          declaredSizeBytes: 68,
          maxSizeBytes: 1024,
          expiresAt: new Date(Date.now() + 60_000).toISOString(),
          objectKey: 'communities/workspace/assets/asset-test/original',
          uploadRef: 'upload_test',
          uploaderId: 1,
          assetPublicRef: 'asset-test',
          communityId: 1,
          communitySlug: 'workspace',
          declaredAssetType: 'image',
          declaredThread: 'post',
        },
        environment,
      )
      const response = await createApp({ environment }).request(
        'http://assets-hub.groupher-workspace.localhost/uploads',
        {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ capability }),
        },
      )
      expect(response.status).toBe(200)
      expect(await response.json()).toMatchObject({
        result: {
          upload: {
            url: 'https://assets-hub.groupher-workspace.localhost/local/uploads/upload_test',
          },
        },
      })
    } finally {
      await rm(directory, { recursive: true, force: true })
    }
  })

  it('requires explicit local issuer and JWKS configuration before reporting ready', async () => {
    const app = createApp({
      environment: {
        ...localEnvironment,
        SERVICE_AUTH_ISSUER: undefined,
        SERVICE_AUTH_JWKS_URL: undefined,
      },
    })

    const response = await app.request('/health/ready')

    expect(response.status).toBe(503)
    expect(await response.json()).toMatchObject({
      checks: [
        {
          message: expect.stringContaining('SERVICE_AUTH_ISSUER, SERVICE_AUTH_JWKS_URL'),
          status: 'down',
        },
      ],
    })
  })

  it('keeps public routes available and fails internal auth closed for an invalid JWKS URL', async () => {
    const fixture = await serviceToken()
    vi.stubGlobal(
      'fetch',
      vi.fn(
        async () =>
          new Response(JSON.stringify(fixture.jwks), {
            headers: { 'content-type': 'application/json' },
          }),
      ),
    )
    const validApp = createApp({
      environment: {
        ...localEnvironment,
        SERVICE_AUTH_JWKS_URL: 'http://assets-auth.test/.well-known/jwks.json',
      },
    })
    const validResponse = await validApp.request('/internal/assets/delete', {
      body: JSON.stringify({}),
      headers: { authorization: `Bearer ${fixture.token}`, 'content-type': 'application/json' },
      method: 'POST',
    })
    expect(validResponse.status).toBe(400)

    const warn = vi.spyOn(console, 'warn').mockImplementation(() => undefined)
    const app = createApp({
      environment: {
        ...localEnvironment,
        SERVICE_AUTH_JWKS_URL: 'not-a-url',
      },
    })

    expect((await app.request('/health')).status).toBe(200)
    expect((await app.request('/health/ready')).status).toBe(503)
    expect(warn).toHaveBeenCalledWith(
      '[assets-hub] Invalid service-auth verifier configuration',
      expect.objectContaining({ error: expect.any(String) }),
    )
    expect(
      (
        await app.request('/internal/assets/delete', {
          headers: { authorization: `Bearer ${fixture.token}` },
          method: 'POST',
        })
      ).status,
    ).toBe(401)
  })

  it('reports an invalid verifier configuration as unready outside local mode', async () => {
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => undefined)
    const app = createApp({ environment: { SERVICE_AUTH_JWKS_URL: 'not-a-url' } })

    const response = await app.request('/health/ready')

    expect(response.status).toBe(503)
    expect(await response.json()).toMatchObject({
      checks: [
        {
          message: 'Invalid service-auth verifier configuration.',
          status: 'down',
        },
      ],
    })
    expect(warn).toHaveBeenCalledOnce()
  })
})
