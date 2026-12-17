import { GROUPHER_AUTH_CSRF_HEADER, GROUPHER_AUTH_CSRF_VALUE } from '@groupher/contracts/auth'
import { describe, expect, it, vi } from 'vitest'

import worker from './index'

const fetcher = (name: string) => ({
  fetch: vi.fn(async (request: Request) =>
    Response.json({ name, url: request.url, headers: Object.fromEntries(request.headers) }),
  ),
})

const createEnv = () =>
  ({
    LANDING: fetcher('landing'),
    COMMUNITY: fetcher('community'),
    AUTH: fetcher('auth'),
    MCP: fetcher('mcp'),
    MCP_RESOURCE: 'https://mcp.groupher.com',
    MCP_ACCESS: 'public',
    MCP_ALLOWED_IPS: '',
    PRESS: fetcher('press'),
    API_SITE: 'https://groupher-api.fly.dev',
    API_TOKEN_RATE_LIMITER: { limit: vi.fn(async () => ({ success: true })) },
    API_TOKEN_ORIGIN_SECRET: 'edge-test-proof',
    PRESS_PUBLIC_DISABLED: 'false',
    CUSTOM_DOMAIN_COMMUNITIES: '{"talk.example.com":"home"}',
    NODE_ENV: 'test',
    CF_VERSION_METADATA: { id: 'version-1', tag: '', timestamp: '2026-08-24T00:00:00Z' },
  }) as unknown as Env

const dispatch = (request: Request, env = createEnv()) =>
  worker.fetch(request as Parameters<typeof worker.fetch>[0], env)

describe('edge-router', () => {
  it('restricts discovery, browser consent, token and tool traffic to Cloudflare client IPs', async () => {
    const env = createEnv()
    env.MCP_ACCESS = 'restricted'
    env.MCP_ALLOWED_IPS = '192.0.2.5,2001:db8::5'
    for (const [path, method] of [
      ['/.well-known/oauth-protected-resource', 'GET'],
      ['/.well-known/oauth-authorization-server', 'GET'],
      ['/authorize', 'GET'],
      ['/authorize', 'POST'],
      ['/authorize/resume', 'GET'],
      ['/oauth/token', 'POST'],
      ['/', 'POST'],
    ]) {
      const url = 'https://mcp.groupher.com' + path
      const refused = await dispatch(
        new Request(url, {
          method,
          headers: { 'cf-connecting-ip': '192.0.2.6', 'x-forwarded-for': '192.0.2.5' },
        }),
        env,
      )
      expect(refused.status).toBe(403)
      expect(refused.headers.get('cache-control')).toBe('no-store')
      const accepted = await dispatch(
        new Request(url, {
          method,
          headers: { 'cf-connecting-ip': '2001:db8::5' },
        }),
        env,
      )
      expect(accepted.status).toBe(200)
    }
    expect(env.MCP.fetch).toHaveBeenCalledTimes(7)
  })

  it('fails closed before calling the MCP binding and keeps platform routes available', async () => {
    const env = createEnv()
    env.MCP_ACCESS = 'restricted'
    env.MCP_ALLOWED_IPS = '192.0.2.5'
    expect((await dispatch(new Request(env.MCP_RESOURCE), env)).status).toBe(403)
    env.MCP_ACCESS = 'disabled'
    const disabled = await dispatch(new Request(env.MCP_RESOURCE), env)
    expect(disabled.status).toBe(503)
    expect(disabled.headers.get('cache-control')).toBe('no-store')
    expect(env.MCP.fetch).not.toHaveBeenCalled()
    expect((await dispatch(new Request('https://groupher.com/health'), env)).status).toBe(200)
  })

  it('forwards Publisher POST body and caller cookies to the Community binding', async () => {
    const env = createEnv()
    const body = JSON.stringify({ action: 'comment.create', commandId: 'acceptance-command' })
    await dispatch(
      new Request('https://groupher.com/api/content/publish', {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-groupher-csrf': '1',
          cookie: 'groupher-auth.token=access-proof',
        },
        body,
      }),
      env,
    )
    const forwarded = vi.mocked(env.COMMUNITY!.fetch).mock.calls[0][0] as Request
    expect(forwarded.url).toBe('https://groupher.com/api/content/publish')
    expect(forwarded.method).toBe('POST')
    expect(forwarded.headers.get('cookie')).toBe('groupher-auth.token=access-proof')
    expect(forwarded.headers.get('x-groupher-csrf')).toBe('1')
    expect(await forwarded.text()).toBe(body)
  })

  it('rejects mixed widget credentials with the installation origin decision', async () => {
    const origin = 'https://customer.example'
    const url = 'https://groupher.com/api/widget/graphql?widgetId=w_AAECAwQFBgcICQoLDA0ODw'
    const upstream = vi.fn(
      async () =>
        new Response(null, {
          status: 204,
          headers: { 'access-control-allow-origin': origin },
        }),
    )
    vi.stubGlobal('fetch', upstream)
    try {
      const response = await dispatch(
        new Request(url, {
          method: 'POST',
          headers: { origin, authorization: 'Bearer example' },
        }),
      )
      expect(upstream).toHaveBeenCalledTimes(1)
      expect(upstream).toHaveBeenCalledWith(
        new URL(url.replace('groupher.com/', 'groupher-api.fly.dev/')),
        expect.objectContaining({ method: 'OPTIONS' }),
      )
      expect(response.status).toBe(400)
      expect(response.headers.get('access-control-allow-origin')).toBe(origin)
      expect(await response.json()).toMatchObject({
        errors: [{ extensions: { code: 'WIDGET_MIXED_CREDENTIALS' } }],
      })
    } finally {
      vi.unstubAllGlobals()
    }
  })

  it('owns only the exact health endpoint', async () => {
    const health = await dispatch(new Request('https://groupher.com/health'))
    expect(health.status).toBe(200)
    expect(await health.json()).toMatchObject({
      service: 'edge-router',
      version: 'version-1',
      uptimeMs: expect.any(Number),
    })
    expect((await dispatch(new Request('https://groupher.com/health/dash'))).status).toBe(404)
  })

  it('uses Service Bindings for first-party Workers', async () => {
    const env = createEnv()
    await dispatch(new Request('https://groupher.com/pricing'), env)
    await dispatch(new Request('https://groupher.com/home'), env)
    await dispatch(new Request('https://groupher.com/api/auth/session'), env)

    expect(env.LANDING!.fetch).toHaveBeenCalledOnce()
    expect(env.COMMUNITY!.fetch).toHaveBeenCalledOnce()
    expect(env.AUTH!.fetch).toHaveBeenCalledOnce()
  })

  it('maps Landing public assets to the Vite static bundle', async () => {
    const env = createEnv()
    await dispatch(new Request('https://groupher.com/landing/assets/app.js'), env)

    const request = vi.mocked(env.LANDING!.fetch).mock.calls[0][0] as Request
    expect(new URL(request.url).pathname).toBe('/assets/app.js')
  })

  it('rewrites custom domains internally while preserving the public host', async () => {
    const env = createEnv()
    const response = await dispatch(
      new Request('https://talk.example.com/post/123', {
        headers: {
          'x-forwarded-host': 'spoofed.example.com',
          'x-groupher-community-slug': 'spoofed',
        },
      }),
      env,
    )
    const body = (await response.json()) as { url: string; headers: Record<string, string> }

    expect(body.url).toBe('https://talk.example.com/home/post/123')
    expect(body.headers['x-forwarded-host']).toBe('talk.example.com')
    expect(body.headers['x-forwarded-proto']).toBe('https')
    expect(body.headers['x-groupher-community-slug']).toBe('home')
  })

  it('cleans credentials from Press output', async () => {
    const env = createEnv()
    await dispatch(
      new Request('https://groupher.com/home/post/a.md', {
        headers: { authorization: 'Bearer secret', cookie: 'private=yes' },
      }),
      env,
    )

    const forwarded = vi.mocked(env.PRESS.fetch).mock.calls[0][0] as Request
    expect(forwarded.url).toBe('https://groupher.com/home/post/a.md')
    expect(forwarded.headers.has('authorization')).toBe(false)
    expect(forwarded.headers.has('cookie')).toBe(false)
  })

  it('uses the Press Service Binding and can stop Press output without affecting other routes', async () => {
    const env = createEnv()
    env.PRESS_PUBLIC_DISABLED = 'true'
    const response = await dispatch(new Request('https://groupher.com/home/post/a.md'), env)
    expect(response.status).toBe(503)
    expect(response.headers.get('cache-control')).toBe('no-store')
    expect(env.PRESS.fetch).not.toHaveBeenCalled()

    env.PRESS_PUBLIC_DISABLED = 'false'
    expect((await dispatch(new Request('https://groupher.com/home'), env)).status).toBe(200)
  })

  it('fails closed when the Press output switch is missing or invalid', async () => {
    for (const setting of [undefined, 'invalid']) {
      const env = createEnv()
      if (setting === undefined) delete (env as Partial<Env>).PRESS_PUBLIC_DISABLED
      else env.PRESS_PUBLIC_DISABLED = setting

      const response = await dispatch(new Request('https://groupher.com/home/feed.xml'), env)
      expect(response.status).toBe(503)
      expect(response.headers.get('cache-control')).toBe('no-store')
      expect(env.PRESS.fetch).not.toHaveBeenCalled()
    }
  })

  it('returns no-store 503 when Press throws without falling back', async () => {
    const env = createEnv()
    vi.mocked(env.PRESS.fetch).mockRejectedValueOnce(new Error('Worker exceeded resource limits'))
    const errorLog = vi.spyOn(console, 'error').mockImplementation(() => {})
    try {
      const response = await dispatch(new Request('https://groupher.com/home/llms.txt'), env)
      expect(response.status).toBe(503)
      expect(response.headers.get('cache-control')).toBe('no-store')
      expect(response.headers.get('retry-after')).toBe('60')
      expect(env.COMMUNITY!.fetch).not.toHaveBeenCalled()
      expect(errorLog).toHaveBeenCalledOnce()
    } finally {
      errorLog.mockRestore()
    }
  })

  it('keeps non-Press exceptions as errors', async () => {
    const env = createEnv()
    vi.mocked(env.COMMUNITY!.fetch).mockRejectedValueOnce(new Error('community unavailable'))
    const errorLog = vi.spyOn(console, 'error').mockImplementation(() => {})
    try {
      await expect(dispatch(new Request('https://groupher.com/home'), env)).rejects.toThrow(
        'community unavailable',
      )
    } finally {
      errorLog.mockRestore()
    }
  })

  it('forwards the API bearer and strips browser cookies', async () => {
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockResolvedValue(new Response('ok'))
    await dispatch(
      new Request('https://groupher.com/api/graphql', {
        method: 'POST',
        headers: {
          authorization: 'Bearer grp_' + 'a'.repeat(43),
          cookie: 'groupher-auth.token=test',
        },
        body: '{}',
      }),
    )
    const forwarded = fetchSpy.mock.calls[0][0] as Request
    expect(forwarded.url).toBe('https://groupher-api.fly.dev/api/graphql')
    expect(forwarded.headers.get('authorization')).toBe('Bearer grp_' + 'a'.repeat(43))
    expect(forwarded.headers.has('cookie')).toBe(false)
  })

  it('counts the credential digest and stops limited requests before Phoenix', async () => {
    const env = createEnv()
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockResolvedValue(new Response('ok'))
    const limit = vi.mocked(env.API_TOKEN_RATE_LIMITER.limit)
    limit.mockResolvedValueOnce({ success: false })
    const token = 'grp_' + 'a'.repeat(43)
    const request = (authorization: string) =>
      new Request('https://groupher.com/api/graphql', {
        method: 'POST',
        headers: { authorization, 'x-groupher-api-origin': 'spoofed' },
      })

    const denied = await dispatch(request('bearer   ' + token), env)
    expect(denied.status).toBe(429)
    expect(denied.headers.get('retry-after')).toBe('60')
    expect(fetchSpy).not.toHaveBeenCalled()
    expect((await dispatch(request('Basic invalid'), env)).status).toBe(401)
    expect(limit).toHaveBeenCalledTimes(1)
    await dispatch(request('Bearer ' + token), env)
    await dispatch(request('Bearer grp_' + 'b'.repeat(43)), env)
    const keys = limit.mock.calls.map(([{ key }]) => key)
    expect(keys[0]).toMatch(/^[0-9a-f]{64}$/)
    expect(keys[1]).toBe(keys[0])
    expect(keys[2]).not.toBe(keys[0])
    expect((fetchSpy.mock.calls[0][0] as Request).headers.get('x-groupher-api-origin')).toBe(
      'edge-test-proof',
    )
  })

  it('rejects community credentials on the product path before forwarding the session', async () => {
    const fetcher = vi.fn()
    vi.stubGlobal('fetch', fetcher)
    const response = await worker.fetch(
      new Request('https://groupher.com/graphql', {
        method: 'POST',
        headers: {
          authorization: 'Bearer grp_candidate',
          cookie: 'groupher-auth.token=session',
        },
      }),
      createEnv(),
    )

    expect(response.status).toBe(403)
    expect(fetcher).not.toHaveBeenCalled()
  })

  it('enforces browser GraphQL CSRF and keeps only the Groupher auth cookie', async () => {
    expect(
      (await dispatch(new Request('https://groupher.com/graphql', { method: 'POST', body: '{}' })))
        .status,
    ).toBe(400)

    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockResolvedValue(new Response('ok'))
    await dispatch(
      new Request('https://groupher.com/graphql?op=viewer', {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          [GROUPHER_AUTH_CSRF_HEADER]: GROUPHER_AUTH_CSRF_VALUE,
          authorization: 'Bearer secret',
          cookie: 'other=no; groupher-auth.token=token%20value',
        },
        body: '{}',
      }),
    )

    const forwarded = fetchSpy.mock.calls[0][0] as Request
    expect(forwarded.url).toBe('https://groupher-api.fly.dev/graphql?op=viewer')
    expect(forwarded.headers.has('authorization')).toBe(false)
    expect(forwarded.headers.get('cookie')).toBe('groupher-auth.token=token%20value')
  })

  it('does not know independent product hosts or removed root paths', async () => {
    expect((await dispatch(new Request('https://dash.groupher.com/'))).status).toBe(404)
    expect((await dispatch(new Request('https://groupher.com/apply'))).status).toBe(404)
    expect((await dispatch(new Request('https://groupher.com/home/dashboard'))).status).toBe(404)
  })

  it('accepts local platform hosts only in the development configuration', async () => {
    expect((await dispatch(new Request('https://groupher.localhost/health'))).status).toBe(404)

    const env = { ...createEnv(), NODE_ENV: 'development' } as unknown as Env
    expect((await dispatch(new Request('https://groupher.localhost/health'), env)).status).toBe(200)
    expect((await dispatch(new Request('http://localhost/health'), env)).status).toBe(200)
    expect((await dispatch(new Request('http://127.0.0.1/health'), env)).status).toBe(200)
  })
})

describe('MCP Worker binding', () => {
  it('forwards consent body, cookies and redirect while preventing cache', async () => {
    const env = createEnv()
    const cookies = new Headers({ location: 'http://127.0.0.1:8610/callback?code=fixture' })
    cookies.append('set-cookie', 'a=yes; Secure')
    cookies.append('set-cookie', 'b=yes; Secure')
    vi.mocked(env.MCP.fetch).mockResolvedValueOnce(
      new Response(null, { status: 303, headers: cookies }),
    )

    const response = await dispatch(
      new Request('https://mcp.groupher.com/authorize', {
        method: 'POST',
        headers: {
          cookie: 'session=fixture',
          origin: 'https://mcp.groupher.com',
          'x-request-id': 'forged',
        },
        body: new URLSearchParams({ consent: 'yes' }),
      }),
      env,
    )
    const forwarded = vi.mocked(env.MCP.fetch).mock.calls[0][0] as Request
    expect(forwarded.redirect).toBe('manual')
    expect(forwarded.headers.get('cookie')).toBe('session=fixture')
    expect(forwarded.headers.get('origin')).toBe('https://mcp.groupher.com')
    expect(forwarded.headers.get('x-request-id')).not.toBe('forged')
    expect(await forwarded.text()).toBe('consent=yes')
    expect(response.status).toBe(303)
    expect(response.headers.get('location')).toBe(cookies.get('location'))
    expect(response.headers.getSetCookie()).toEqual(cookies.getSetCookie())
    expect(response.headers.get('x-request-id')).toBe(forwarded.headers.get('x-request-id'))
    expect(response.headers.get('cache-control')).toBe('no-store')
    expect(env.API_TOKEN_RATE_LIMITER.limit).not.toHaveBeenCalled()
  })

  it.each([
    [401, 'www-authenticate', 'Bearer realm="mcp"'],
    [429, 'retry-after', '19'],
  ])('passes through status %s and its protocol header', async (status, key, value) => {
    const env = createEnv()
    vi.mocked(env.MCP.fetch).mockResolvedValueOnce(
      new Response('fixture', { status, headers: { [key]: value } }),
    )
    const response = await dispatch(
      new Request('https://mcp.groupher.com', {
        method: 'POST',
        headers: {
          authorization: 'Bearer fixture',
          cookie: 'session=fixture',
          'mcp-protocol-version': '2025-11-25',
          accept: 'application/json, text/event-stream',
        },
        body: '{}',
      }),
      env,
    )
    const forwarded = vi.mocked(env.MCP.fetch).mock.calls[0][0] as Request
    expect(forwarded.headers.get('cookie')).toBeNull()
    expect(forwarded.headers.get('authorization')).toBe('Bearer fixture')
    expect(forwarded.headers.get('mcp-protocol-version')).toBe('2025-11-25')
    expect(response.status).toBe(status)
    expect(response.headers.get(key)).toBe(value)
    expect(await response.text()).toBe('fixture')
  })

  it('rejects wrong methods and missing or failing bindings', async () => {
    const env = createEnv()
    const url = 'https://mcp.groupher.com/oauth/token'
    const wrongMethod = await dispatch(new Request(url), env)
    expect(wrongMethod.status).toBe(405)
    expect(wrongMethod.headers.get('allow')).toBe('POST')
    const post = () => new Request(url, { method: 'POST', body: 'fixture' })
    const missing = { ...env, MCP: undefined } as unknown as Env
    expect((await dispatch(post(), missing)).status).toBe(503)
    vi.mocked(env.MCP.fetch).mockRejectedValueOnce(new Error('private-value'))
    const failure = await dispatch(post(), env)
    expect(failure.status).toBe(502)
    expect(await failure.text()).toBe('MCP unavailable')
  })
})
