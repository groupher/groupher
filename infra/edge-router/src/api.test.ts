import { afterEach, describe, expect, it, vi } from 'vitest'

import worker from './api'

const token = 'grp_' + 'a'.repeat(43)
const ip = '203.0.113.10'
const makeEnv = () => ({
  API_IP_RATE_LIMITER: { limit: vi.fn(async (_input: { key: string }) => ({ success: true })) },
  API_TOKEN_RATE_LIMITER: { limit: vi.fn(async (_input: { key: string }) => ({ success: true })) },
  API_TOKEN_ORIGIN_SECRET: 'proof',
})

const request = (authorization: string, method = 'POST', clientIp = ip) =>
  new Request('https://api.groupher.com/graphql', {
    method,
    headers: {
      authorization,
      'cf-connecting-ip': clientIp,
      cookie: 'groupher-auth.token=session',
      'x-groupher-api-origin': 'untrusted',
      'x-forwarded-for': 'spoofed',
    },
  })

afterEach(() => {
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('API Worker', () => {
  it('limits by one client IP and distinct digests before adding the origin proof', async () => {
    const env = makeEnv()
    const upstream = vi.fn(async (_request: Request, _options: RequestInit) => new Response())
    vi.stubGlobal('fetch', upstream)

    for (const raw of [token, 'grp_' + 'b'.repeat(43)]) {
      expect((await worker.fetch(request('bEaReR  ' + raw), env)).status).toBe(200)
      const [forwarded, options] = upstream.mock.calls.at(-1)!
      const headers = new Headers(options.headers)
      expect(forwarded.url).toBe('https://groupher-api.fly.dev/graphql')
      expect(headers.get('x-groupher-api-origin')).toBe('proof')
      expect(headers.get('x-forwarded-for')).toBe(ip)
      expect(headers.has('cookie')).toBe(false)
      expect(options.redirect).toBe('manual')
    }

    expect(env.API_IP_RATE_LIMITER.limit.mock.calls).toEqual([[{ key: ip }], [{ key: ip }]])
    const digests = env.API_TOKEN_RATE_LIMITER.limit.mock.calls.map(([{ key }]) => key)
    expect(digests).toEqual([
      expect.stringMatching(/^[0-9a-f]{64}$/),
      expect.stringMatching(/^[0-9a-f]{64}$/),
    ])
    expect(new Set(digests).size).toBe(2)
  })

  it('applies IP limits before checking format and announces the retry period for each limit', async () => {
    const env = makeEnv()
    const upstream = vi.fn()
    vi.stubGlobal('fetch', upstream)
    const valid = request('Bearer ' + token)
    valid.headers.set('x-request-id', 'forged')
    const event = vi.spyOn(console, 'info').mockImplementation(() => {})

    expect((await worker.fetch(request('Bearer grp_invalid'), env)).status).toBe(401)
    expect(env.API_IP_RATE_LIMITER.limit).toHaveBeenCalledTimes(1)
    expect(env.API_TOKEN_RATE_LIMITER.limit).not.toHaveBeenCalled()

    env.API_IP_RATE_LIMITER.limit.mockResolvedValueOnce({ success: false })
    const byIp = await worker.fetch(valid, env)
    expect(byIp.status).toBe(429)
    expect(byIp.headers.get('retry-after')).toBe('10')

    env.API_TOKEN_RATE_LIMITER.limit.mockResolvedValueOnce({ success: false })
    const byToken = await worker.fetch(valid, env)
    expect(byToken.status).toBe(429)
    expect(byToken.headers.get('retry-after')).toBe('60')
    const ids = [byIp, byToken].map((response) => response.headers.get('x-request-id'))
    expect(ids).toEqual([
      expect.stringMatching(/^[0-9a-f-]{36}$/),
      expect.stringMatching(/^[0-9a-f-]{36}$/),
    ])
    expect(new Set(ids).size).toBe(2)
    expect(event.mock.calls.map(([message]) => JSON.parse(message))).toEqual([
      { event: 'api_graphql_rate_limited', layer: 'ip', request_id: ids[0] },
      { event: 'api_graphql_rate_limited', layer: 'token', request_id: ids[1] },
    ])
    expect(event.mock.calls.flat().join()).not.toContain(token)
    expect(upstream).not.toHaveBeenCalled()
  })

  it('isolates missing client IP and binding failures from ordinary forwarding', async () => {
    const env = makeEnv()
    const upstream = vi.fn(async (_request: Request, _options: RequestInit) => new Response())
    vi.stubGlobal('fetch', upstream)
    const valid = request('Bearer ' + token)
    const event = vi.spyOn(console, 'error').mockImplementation(() => {})

    const missingIp = await worker.fetch(request('Bearer ' + token, 'POST', ''), env)
    env.API_IP_RATE_LIMITER.limit.mockRejectedValueOnce(new Error(token))
    const ipFailure = await worker.fetch(valid, env)
    env.API_TOKEN_RATE_LIMITER.limit.mockRejectedValueOnce(new Error(token))
    const tokenFailure = await worker.fetch(valid, env)
    const responses = [missingIp, ipFailure, tokenFailure]
    expect(responses.map((response) => response.status)).toEqual([503, 503, 503])
    const ids = responses.map((response) => response.headers.get('x-request-id'))
    expect(new Set(ids).size).toBe(3)
    ids.forEach((id) => expect(id).toMatch(/^[0-9a-f-]{36}$/))
    expect(event.mock.calls.map(([message]) => JSON.parse(message))).toEqual(
      ['missing_client_ip', 'ip_binding', 'token_binding'].map((reason, index) => ({
        event: 'api_graphql_unavailable',
        reason,
        request_id: ids[index],
      })),
    )
    expect(upstream).not.toHaveBeenCalled()
    expect(event.mock.calls.flat().join()).not.toContain(token)

    const ordinary = await worker.fetch(request('Bearer service-or-sdk'), env)
    expect(ordinary.status).toBe(200)
    const headers = new Headers(upstream.mock.calls[0][1].headers)
    expect(headers.get('authorization')).toBe('Bearer service-or-sdk')
    expect(headers.has('x-groupher-api-origin')).toBe(false)
    expect(env.API_IP_RATE_LIMITER.limit).toHaveBeenCalledTimes(2)
    expect(env.API_TOKEN_RATE_LIMITER.limit).toHaveBeenCalledTimes(1)
  })

  it.each([
    ['/health', false],
    ['/graphiql', false],
    ['/graphql', false],
    ['/mcp/graphql', true],
    ['/mcp/authorization', true],
    ['/mcp/authorization/issue', true],
    ['/internal/observer/mcp-calls', true],
    ['/internal/observer/mcp-feedbacks', true],
  ])('forwards %s with the applicable MCP correlation header', async (path, isMcp) => {
    const env = makeEnv()
    const upstream = vi.fn(async (_request: Request, _options: RequestInit) => new Response())
    const requestId = 'a7b82cff-e617-4b7b-a6d1-83f6407af6a1'
    vi.stubGlobal('fetch', upstream)

    const response = await worker.fetch(
      new Request('https://api.groupher.com' + path, {
        headers: {
          'x-groupher-api-origin': 'untrusted',
          'x-groupher-mcp-request-id': requestId,
        },
      }),
      env,
    )

    expect(response.status).toBe(200)
    const [request, options] = upstream.mock.calls[0]
    expect(request.url).toBe('https://groupher-api.fly.dev' + path)
    const headers = new Headers(options.headers)
    expect(headers.has('x-groupher-api-origin')).toBe(false)
    expect(headers.get('x-groupher-mcp-request-id')).toBe(isMcp ? requestId : null)
    expect(env.API_IP_RATE_LIMITER.limit).not.toHaveBeenCalled()
  })

  it('rejects community token requests outside POST without checking quotas', async () => {
    const env = makeEnv()
    const response = await worker.fetch(request('Bearer ' + token, 'GET'), env)
    expect(response.status).toBe(405)
    expect(response.headers.get('allow')).toBe('POST')
    expect(env.API_IP_RATE_LIMITER.limit).not.toHaveBeenCalled()
  })
})
