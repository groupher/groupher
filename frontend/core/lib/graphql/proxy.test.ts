import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

import { proxyGraphQLRequest, proxySubmissionAsset } from './proxy'

describe('proxyGraphQLRequest', () => {
  beforeEach(() => {
    vi.stubEnv('GRAPHQL_ENDPOINT', 'https://api.groupher.test/graphiql')
  })

  afterEach(() => {
    vi.unstubAllEnvs()
  })

  it('forwards only Groupher auth and viewer session cookies', async () => {
    const token = 'phoenix token'
    const fetcher = vi.fn(async () => Response.json({ data: { me: { login: 'dev' } } }))
    const request = new Request('https://groupher.test/graphql?query=%7Bme%7Blogin%7D%7D', {
      headers: {
        accept: 'application/json',
        authorization: 'Bearer browser-token',
        cookie: `theme=dark; groupher-auth.token=${encodeURIComponent(token)}; groupher-viewer=visitor-1`,
        'user-agent': 'GroupherBrowser/1.0',
        'x-forwarded-for': '203.0.113.2',
        'x-edge-request-id': 'edge::request',
      },
    })

    const response = await proxyGraphQLRequest(request, fetcher)

    expect(response.status).toBe(200)
    expect(await response.json()).toEqual({ data: { me: { login: 'dev' } } })
    expect(fetcher).toHaveBeenCalledOnce()

    const [url, init] = fetcher.mock.calls[0]! as unknown as [URL, RequestInit]
    const headers = init.headers as Headers

    expect(String(url)).toBe('https://api.groupher.test/graphql?query=%7Bme%7Blogin%7D%7D')
    expect(headers.has('authorization')).toBe(false)
    expect(headers.get('cookie')).toBe(
      'groupher-auth.token=phoenix%20token; groupher-viewer=visitor-1',
    )
    expect(headers.get('accept')).toBe('application/json')
    expect(headers.get('user-agent')).toBe('GroupherBrowser/1.0')
    expect(headers.has('x-forwarded-for')).toBe(false)
    expect(headers.has('x-edge-request-id')).toBe(false)
  })

  it('forwards an anonymous viewer session without an auth cookie', async () => {
    const fetcher = vi.fn(async () =>
      Response.json(
        { data: { trackArticleView: { tracked: true } } },
        { headers: { 'set-cookie': 'groupher-viewer=visitor-2; Path=/; HttpOnly' } },
      ),
    )
    const request = new Request('https://groupher.test/graphql', {
      body: JSON.stringify({ query: 'mutation { trackArticleView { tracked } }' }),
      headers: {
        cookie: 'theme=dark; groupher-viewer=visitor-1',
        'content-type': 'application/json',
        'x-groupher-csrf': '1',
      },
      method: 'POST',
    })

    const response = await proxyGraphQLRequest(request, fetcher)
    const [, init] = fetcher.mock.calls[0]! as unknown as [URL, RequestInit]

    expect((init.headers as Headers).get('cookie')).toBe('groupher-viewer=visitor-1')
    expect(response.headers.get('set-cookie')).toContain('groupher-viewer=visitor-2')
  })

  it('keeps anonymous GraphQL requests anonymous', async () => {
    const fetcher = vi.fn(async () => Response.json({ data: { me: null } }))
    const request = new Request('https://groupher.test/graphql', {
      body: JSON.stringify({ query: '{ me { login } }' }),
      headers: {
        'content-type': 'application/json',
        'x-groupher-csrf': '1',
      },
      method: 'POST',
    })

    await proxyGraphQLRequest(request, fetcher)

    const [, init] = fetcher.mock.calls[0]! as unknown as [URL, RequestInit]
    const headers = init.headers as Headers

    expect(init.method).toBe('POST')
    expect(headers.get('content-type')).toBe('application/json')
    expect(headers.has('authorization')).toBe(false)
    expect(headers.has('cookie')).toBe(false)
    expect(await new Response(init.body).text()).toBe('{"query":"{ me { login } }"}')
  })

  it('forwards the expected account independently of the current session cookie', async () => {
    const fetcher = vi
      .fn<typeof fetch>()
      .mockResolvedValue(
        Response.json(
          { errors: [{ extensions: { code: 'command_account_mismatch' } }] },
          { status: 409 },
        ),
      )
    const response = await proxyGraphQLRequest(
      new Request('https://groupher.test/graphql', {
        body: JSON.stringify({ query: 'mutation Save { save }' }),
        headers: {
          'content-type': 'application/json',
          'x-groupher-csrf': '1',
          'x-groupher-expected-account': 'user:alice',
          cookie: 'groupher-auth.token=bob-token',
        },
        method: 'POST',
      }),
      fetcher,
    )
    const headers = new Headers(fetcher.mock.calls[0]?.[1]?.headers)
    expect(headers.get('x-groupher-expected-account')).toBe('user:alice')
    expect(headers.get('cookie')).toBe('groupher-auth.token=bob-token')
    expect(response.status).toBe(409)
  })

  it('does not forward compression metadata after fetch decodes the body', async () => {
    const fetcher = vi.fn(
      async () =>
        new Response(JSON.stringify({ data: { me: null } }), {
          headers: {
            'content-encoding': 'gzip',
            'content-length': '22',
            'content-type': 'application/json',
          },
        }),
    )

    const response = await proxyGraphQLRequest(
      new Request('https://groupher.test/graphql?query=%7Bme%7D'),
      fetcher,
    )

    expect(response.headers.has('content-encoding')).toBe(false)
    expect(response.headers.has('content-length')).toBe(false)
    expect(await response.json()).toEqual({ data: { me: null } })
  })

  it('preserves multiple upstream Set-Cookie values', async () => {
    const upstream = new Headers({ 'content-type': 'application/json' })
    upstream.append('set-cookie', 'groupher-viewer=visitor-2; Path=/; HttpOnly')
    upstream.append('set-cookie', 'groupher-auth.token=token-2; Path=/; HttpOnly')
    const fetcher = vi.fn(async () => new Response('{"data":{}}', { headers: upstream }))

    const response = await proxyGraphQLRequest(
      new Request('https://groupher.test/graphql'),
      fetcher,
    )

    const cookies = response.headers.getSetCookie?.() || []
    expect(cookies).toHaveLength(2)
    expect(cookies[0]).toContain('groupher-viewer=visitor-2')
    expect(cookies[1]).toContain('groupher-auth.token=token-2')
  })
})

describe('proxySubmissionAsset', () => {
  const path = '/api/submission-attachments/2/af4ea3ef-75c9-4236-a03e-5ddc5ca1ac75/comment/4'
  afterEach(() => vi.unstubAllEnvs())

  it('streams protected bytes and preserves the download disposition without caching', async () => {
    vi.stubEnv('GRAPHQL_ENDPOINT', 'https://api.groupher.test/graphql')
    const fetcher = vi.fn(
      async (_url: URL | RequestInfo, _init?: RequestInit) =>
        new Response(new Uint8Array([0, 255]), {
          headers: {
            'content-type': 'application/octet-stream',
            'content-disposition': 'attachment',
            'cache-control': 'public',
            'set-cookie': 'unrelated=1',
          },
        }),
    )
    const request = new Request('https://community.test' + path + '?ignored=true', {
      headers: { cookie: 'theme=dark; groupher-auth.token=account' },
    })
    const response = await proxySubmissionAsset(request, fetcher)
    const [url, init] = fetcher.mock.calls[0]!
    expect(String(url)).toBe('https://api.groupher.test' + path)
    expect(new Headers(init?.headers).get('cookie')).toBe('groupher-auth.token=account')
    expect(init?.redirect).toBe('manual')
    expect(response.headers.get('cache-control')).toBe('private, no-store')
    expect(response.headers.get('content-disposition')).toBe('attachment')
    expect(response.headers.has('set-cookie')).toBe(false)
    expect(Array.from(new Uint8Array(await response.arrayBuffer()))).toEqual([0, 255])
  })

  it('rejects unrelated paths and withholds upstream redirect locations', async () => {
    vi.stubEnv('GRAPHQL_ENDPOINT', 'https://api.groupher.test/graphql')
    const fetcher = vi.fn(async () => Response.redirect('https://private.test/'))
    const invalid = await proxySubmissionAsset(
      new Request('https://community.test/graphql'),
      fetcher,
    )
    expect(invalid.status).toBe(404)
    expect(fetcher).not.toHaveBeenCalled()
    const response = await proxySubmissionAsset(
      new Request('https://community.test' + path),
      fetcher,
    )
    expect(response.status).toBe(404)
    expect(response.headers.has('location')).toBe(false)
  })
})
