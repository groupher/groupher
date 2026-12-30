import { describe, expect, it, vi } from 'vitest'

import { proxyImportRequest } from './import'

describe('proxyImportRequest', () => {
  it('returns service unavailable when the endpoint is not configured', async () => {
    vi.stubEnv('IMPORT_APP_ENDPOINT', '')
    const fetcher = vi.fn()

    const response = await proxyImportRequest(
      new Request('https://workspace.test/api/artiment/import'),
      { backendToken: 'backend-token', fetcher },
    )

    expect(response.status).toBe(503)
    await expect(response.json()).resolves.toEqual({
      error: {
        code: 'import_unavailable',
        message: 'Import endpoint is not configured.',
      },
      ok: false,
    })
    expect(fetcher).not.toHaveBeenCalled()
  })

  it('forwards the delegated user and Workspace service identity without browser cookies', async () => {
    vi.stubEnv('IMPORT_APP_ENDPOINT', 'https://import.groupher.localhost')
    const fetcher = vi.fn().mockResolvedValue(Response.json({ ok: true }))
    const serviceAuthClient = {
      getToken: vi.fn().mockResolvedValue('workspace-service-token'),
    }
    const request = new Request('https://workspace.test/api/artiment/import?community=home', {
      body: JSON.stringify({ community: 'home' }),
      headers: {
        'Content-Type': 'application/json',
        Cookie: 'browser-session=secret',
      },
      method: 'POST',
    })

    await proxyImportRequest(request, {
      backendToken: 'backend-token',
      fetcher,
      serviceAuthClient,
    })

    expect(serviceAuthClient.getToken).toHaveBeenCalledWith({
      resource: 'https://import.groupher.com/internal',
      scopes: ['docs:import:proxy'],
    })
    const [url, init] = fetcher.mock.calls[0]!
    expect(String(url)).toBe('https://import.groupher.localhost/api/artiment/import?community=home')
    expect(init.method).toBe('POST')
    expect(init.headers.get('authorization')).toBe('Bearer workspace-service-token')
    expect(init.headers.get('x-groupher-user-authorization')).toBe('Bearer backend-token')
    expect(init.headers.has('cookie')).toBe(false)
    await expect(new Response(init.body).json()).resolves.toEqual({ community: 'home' })
  })

  it('forwards raw archive bytes with service credentials and ignores caller identity headers', async () => {
    vi.stubEnv('IMPORT_APP_ENDPOINT', 'https://import.groupher.localhost')
    const fetcher = vi.fn().mockResolvedValue(Response.json({ ok: true }))
    const serviceAuthClient = { getToken: vi.fn().mockResolvedValue('workspace-service-token') }
    const url =
      'https://workspace.test/api/docs/import/archives?communityRef=cm_0123456789abcdef0123456789abcdef&sourceKey=docs'
    const bytes = new Uint8Array([80, 75, 3, 4])
    const request = new Request(url, {
      method: 'POST',
      body: bytes,
      headers: {
        'content-type': 'application/zip',
        'x-groupher-user-authorization': 'forged',
        'x-actor-id': '123',
        cookie: 'session=secret',
      },
    })
    await proxyImportRequest(request, {
      archive: true,
      backendToken: 'user-token',
      fetcher,
      serviceAuthClient,
    })
    const [target, init] = fetcher.mock.calls[0]!
    expect(target.search).toBe('?communityRef=cm_0123456789abcdef0123456789abcdef&sourceKey=docs')
    expect(init.headers.get('x-groupher-user-authorization')).toBe('Bearer user-token')
    expect(init.headers.has('x-actor-id')).toBe(false)
    expect(init.headers.has('cookie')).toBe(false)
    expect(new Uint8Array(init.body)).toEqual(bytes)
  })

  it('rejects oversized declarations and actor ids before contacting the archive service', async () => {
    vi.stubEnv('IMPORT_APP_ENDPOINT', 'https://import.groupher.localhost')
    const fetcher = vi.fn()
    const serviceAuthClient = { getToken: vi.fn().mockResolvedValue('workspace-service-token') }
    const url =
      'https://workspace.test/api/docs/import/archives?communityRef=cm_0123456789abcdef0123456789abcdef&sourceKey=docs'
    const send = (path: string, size: number) =>
      proxyImportRequest(
        new Request(path, {
          method: 'POST',
          body: 'zip',
          headers: { 'content-type': 'application/zip', 'content-length': String(size) },
        }),
        { archive: true, backendToken: 'user-token', fetcher, serviceAuthClient },
      )
    expect((await send(url, 50 * 1024 * 1024 + 1)).status).toBe(413)
    expect((await send(url + '&actorId=1', 3)).status).toBe(400)
    expect(fetcher).not.toHaveBeenCalled()
  })
  it('buffers archive error JSON without forwarding upstream framing or encoding headers', async () => {
    vi.stubEnv('IMPORT_APP_ENDPOINT', 'https://import.groupher.localhost')
    const payload = { errorCode: 'import_dispatch_unavailable', retryable: true }
    const fetcher = vi.fn().mockResolvedValue(
      Response.json(payload, {
        status: 503,
        headers: {
          'content-length': '999',
          'content-encoding': 'gzip',
          'transfer-encoding': 'chunked',
        },
      }),
    )
    const request = new Request(
      'https://workspace.test/api/docs/import/archives?communityRef=cm_0123456789abcdef0123456789abcdef&sourceKey=docs',
      {
        method: 'POST',
        body: 'zip',
        headers: { 'content-type': 'application/zip' },
      },
    )
    const response = await proxyImportRequest(request, {
      archive: true,
      fetcher,
      serviceAuthClient: { getToken: async () => 'token' },
    })
    expect(response.status).toBe(503)
    expect(await response.json()).toEqual(payload)
    for (const header of ['content-length', 'content-encoding', 'transfer-encoding']) {
      expect(response.headers.has(header)).toBe(false)
    }
  })

  it('returns a bounded service error when the response body stalls after headers', async () => {
    vi.stubEnv('IMPORT_APP_ENDPOINT', 'https://import.groupher.localhost')
    const controller = new AbortController()
    const request = new Request(
      'https://workspace.test/api/docs/import/archives?communityRef=cm_0123456789abcdef0123456789abcdef&sourceKey=docs',
      {
        method: 'POST',
        body: 'zip',
        headers: { 'content-type': 'application/zip' },
        signal: controller.signal,
      },
    )
    const fetcher = vi.fn(async (_url: URL, init: RequestInit) => {
      const stream = new ReadableStream({
        start(streamController) {
          init.signal?.addEventListener('abort', () => streamController.error(new Error('aborted')))
        },
      })
      setTimeout(() => controller.abort(), 0)
      return new Response(stream, { status: 503 })
    })
    const response = await proxyImportRequest(request, {
      archive: true,
      fetcher,
      serviceAuthClient: { getToken: async () => 'token' },
    })
    expect(response.status).toBe(503)
    expect(await response.json()).toMatchObject({ error: { code: 'import_unavailable' } })
  })

  it('allows both Phoenix calls and archive transfer within the outer budget', async () => {
    vi.stubEnv('IMPORT_APP_ENDPOINT', 'https://import.groupher.localhost')
    vi.useFakeTimers()
    const timeout = vi.spyOn(AbortSignal, 'timeout').mockImplementation((milliseconds) => {
      const controller = new AbortController()
      setTimeout(() => controller.abort(), milliseconds)
      return controller.signal
    })
    const request = new Request(
      'https://workspace.test/api/docs/import/archives?communityRef=cm_0123456789abcdef0123456789abcdef&sourceKey=docs',
      {
        method: 'POST',
        body: 'zip',
        headers: { 'content-type': 'application/zip' },
      },
    )
    try {
      const pending = proxyImportRequest(request, {
        archive: true,
        fetcher: async (_url, init) => {
          await new Promise((resolve) => setTimeout(resolve, 35_000))
          init?.signal?.throwIfAborted()
          return Response.json({ source: { platform: 'archive' } })
        },
        serviceAuthClient: { getToken: async () => 'token' },
      })
      await vi.advanceTimersByTimeAsync(35_000)
      const result = await pending
      expect(timeout).toHaveBeenCalledWith(90_000)
      expect(result.status).toBe(200)
    } finally {
      timeout.mockRestore()
      vi.useRealTimers()
    }
  })

  it('logs only allowlisted transport details for an archive fetch failure', async () => {
    vi.stubEnv('IMPORT_APP_ENDPOINT', 'http://127.0.0.1:8001')
    const info = vi.spyOn(console, 'info').mockImplementation(() => {})
    const request = new Request(
      'https://workspace.test/api/docs/import/archives?communityRef=cm_0123456789abcdef0123456789abcdef&sourceKey=private',
      {
        method: 'POST',
        body: 'zip',
        headers: { 'content-type': 'application/zip', origin: 'https://workspace.test' },
      },
    )
    const cause = Object.assign(new Error('private'), { code: 'ECONNREFUSED' })
    try {
      const response = await proxyImportRequest(request, {
        archive: true,
        fetcher: async (_url, init) => {
          expect(init?.body).toBeInstanceOf(ArrayBuffer)
          expect(new Headers(init?.headers).has('origin')).toBe(false)
          throw new TypeError('private', { cause })
        },
        serviceAuthClient: { getToken: async () => 'secret' },
      })
      expect(response.status).toBe(503)
      const logs = JSON.stringify(info.mock.calls)
      expect(logs).toContain('failure-ECONNREFUSED')
      expect(logs).toContain('request-ready-local-import')
      expect(logs).not.toMatch(/private|secret|cm_012345/)
    } finally {
      info.mockRestore()
    }
  })

  it.each([300, 302, 307, 308, 399])(
    'rejects upstream %i without forwarding the redirect',
    async (status) => {
      const fetcher = vi.fn().mockResolvedValue(
        Response.json(
          { errorCode: 'export_forbidden' },
          {
            status,
            headers: { location: 'https://other.example.test' },
          },
        ),
      )
      vi.stubEnv('IMPORT_APP_ENDPOINT', 'https://import.groupher.localhost')
      const request = new Request(
        'https://workspace.test/api/docs/import/archives?communityRef=cm_0123456789abcdef0123456789abcdef&sourceKey=docs',
        {
          method: 'POST',
          body: 'zip',
          headers: { 'content-type': 'application/zip' },
        },
      )
      const response = await proxyImportRequest(request, {
        archive: true,
        fetcher,
        serviceAuthClient: { getToken: async () => 'token' },
      })
      expect(fetcher).toHaveBeenCalledOnce()
      expect(fetcher.mock.calls[0]![1].redirect).toBe('manual')
      expect(response.status).toBe(503)
      expect(response.headers.has('location')).toBe(false)
    },
  )
})
