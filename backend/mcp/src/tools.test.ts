import { describe, expect, it, vi } from 'vitest'

import { createGraphqlClient } from './client.ts'
import { TOOL_MANIFEST } from './manifest.ts'
import { createToolHandlers } from './tools.ts'

function response(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

function clientFor(fetchImpl: typeof fetch) {
  return createGraphqlClient({
    endpoint: 'http://127.0.0.1:4000/mcp/graphql',
    token: 'mcp_secret',
    fetchImpl,
  })
}

describe('MCP tool manifest', () => {
  it('validates the same optional 1–90 day window for every analysis tool', () => {
    for (const tool of TOOL_MANIFEST.filter((tool) =>
      tool.name.startsWith('community_analysis_'),
    )) {
      const days = tool.inputSchema.days
      for (const value of [undefined, 1, 90]) expect(days.safeParse(value).success).toBe(true)
      for (const value of [null, -1, 0, 91, 365, 1.5])
        expect(days.safeParse(value).success).toBe(false)
    }
  })

  it('defines unique, non-get tool names', () => {
    const names = TOOL_MANIFEST.map((tool) => tool.name)

    expect(names).toEqual([
      'current_user',
      'list_authorized_communities',
      'community_analysis_overview',
      'community_analysis_pages',
      'community_analysis_sources',
      'community_analysis_traffic',
    ])
    expect(new Set(names).size).toBe(names.length)
    expect(names.every((name) => !name.startsWith('get_'))).toBe(true)
  })
})

describe('MCP tools', () => {
  it('uses the configured endpoint and credential for current user', async () => {
    const fetchImpl = vi.fn().mockResolvedValue(
      response({
        data: { sessionState: { isValid: true, user: { login: 'alice' } } },
      }),
    )

    await expect(
      createToolHandlers(clientFor(fetchImpl)).execute('current_user', {}),
    ).resolves.toEqual({ login: 'alice' })

    const [url, init] = fetchImpl.mock.calls[0]
    expect(url).toBe('http://127.0.0.1:4000/mcp/graphql')
    expect(init.headers.authorization).toBe('Bearer mcp_secret')
    expect(init.headers.cookie).toBeUndefined()
    expect(JSON.parse(init.body).query).toContain('query CurrentUser')
  })

  it('passes only the fixed overview variables', async () => {
    const fetchImpl = vi
      .fn()
      .mockResolvedValue(response({ data: { analysisTrendsOverview: { status: 'unavailable' } } }))
    const handlers = createToolHandlers(clientFor(fetchImpl))

    await handlers.execute('community_analysis_overview', { community: 'acme', days: 7 })

    const body = JSON.parse(fetchImpl.mock.calls[0][1].body)
    expect(body.variables).toEqual({ community: 'acme', days: 7 })
    expect(body.query).toContain('query McpAnalysisTrendsOverview')
  })

  it('keeps the canonical overview projection order', async () => {
    const fetchImpl = vi
      .fn()
      .mockResolvedValue(response({ data: { analysisTrendsOverview: { status: 'unavailable' } } }))
    const handlers = createToolHandlers(clientFor(fetchImpl))

    await handlers.execute('community_analysis_overview', { community: 'acme', days: 7 })

    const query = JSON.parse(fetchImpl.mock.calls[0][1].body).query as string
    expect(query).toMatch(/range\s*\{\s*days\s+startAt\s+endAt\s*\}/)
  })

  it('passes the page dimension with the fixed variables', async () => {
    const fetchImpl = vi
      .fn()
      .mockResolvedValue(response({ data: { analysisTrendPages: { status: 'unavailable' } } }))
    const handlers = createToolHandlers(clientFor(fetchImpl))

    await handlers.execute('community_analysis_pages', {
      community: 'acme',
      days: 14,
      dimension: 'TITLE',
    })

    const body = JSON.parse(fetchImpl.mock.calls[0][1].body)
    expect(body.variables).toEqual({ community: 'acme', days: 14, dimension: 'TITLE' })
    expect(body.query).toContain('query McpAnalysisTrendPages')
  })

  it('passes the source dimension with the fixed variables', async () => {
    const fetchImpl = vi
      .fn()
      .mockResolvedValue(response({ data: { analysisTrendSources: { status: 'unavailable' } } }))
    const handlers = createToolHandlers(clientFor(fetchImpl))

    await handlers.execute('community_analysis_sources', {
      community: 'acme',
      dimension: 'CHANNEL',
    })

    const body = JSON.parse(fetchImpl.mock.calls[0][1].body)
    expect(body.variables).toEqual({ community: 'acme', dimension: 'CHANNEL' })
    expect(body.query).toContain('query McpAnalysisTrendSources')
  })

  it('does not send days when it is omitted', async () => {
    const fetchImpl = vi
      .fn()
      .mockResolvedValue(response({ data: { analysisTrendTraffic: { status: 'unavailable' } } }))
    const handlers = createToolHandlers(clientFor(fetchImpl))

    await handlers.execute('community_analysis_traffic', { community: 'acme' })

    expect(JSON.parse(fetchImpl.mock.calls[0][1].body).variables).toEqual({ community: 'acme' })
  })

  it('rejects unknown tools before sending a request', async () => {
    const fetchImpl = vi.fn()
    const handlers = createToolHandlers(clientFor(fetchImpl))

    await expect(handlers.execute('community_profile', { community: 'acme' })).rejects.toThrow(
      'Unknown MCP tool: community_profile',
    )
    expect(fetchImpl).not.toHaveBeenCalled()
  })

  it('maps GraphQL errors to typed failures', async () => {
    const fetchImpl = vi
      .fn()
      .mockResolvedValue(
        response({ errors: [{ message: 'forbidden', extensions: { code: 4353 } }] }, 403),
      )
    const client = clientFor(fetchImpl)

    await expect(client.query('query X { x }')).rejects.toMatchObject({
      name: 'McpGraphqlError',
      status: 403,
      code: '4353',
      message: 'forbidden',
    })
  })
})

it('preserves Phoenix quota guidance without exposing upstream failures', async () => {
  const send = vi
    .fn()
    .mockResolvedValueOnce(new Response(null, { status: 429, headers: { 'Retry-After': '12' } }))
    .mockResolvedValueOnce(response({ errors: [{ message: 'internal details' }] }, 503))
    .mockResolvedValueOnce(new Response('not JSON'))
    .mockRejectedValueOnce(new DOMException('timeout', 'TimeoutError'))
  const client = clientFor(send)
  await expect(client.query('x')).rejects.toMatchObject({
    status: 429,
    message: expect.stringContaining('Retry after 12s'),
  })
  for (let i = 0; i < 3; i++)
    await expect(client.query('x')).rejects.toMatchObject({
      status: 503,
      message: expect.stringContaining('temporarily unavailable'),
    })
  expect(send.mock.calls[0][1].signal).toBeInstanceOf(AbortSignal)
})
