import { expect, it, vi } from 'vitest'

import { createMcpInsightsDelivery } from './insights-delivery.ts'
import type { McpCallSummary } from './insights.ts'

it('preserves the failed trace barrier after later accepted writes without retrying a tool', async () => {
  const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
  const fetchImpl = vi.fn<typeof fetch>(async (url) => {
    if (String(url).includes('/token'))
      return Response.json({ access_token: 'service', expires_in: 300, scope: 'mcp:observe' })
    return new Response(null, { status: fetchImpl.mock.calls.length === 2 ? 503 : 204 })
  })
  try {
    const delivery = createMcpInsightsDelivery({
      tokenEndpoint: new URL('https://auth.example/token'),
      phoenixEndpoint: new URL('https://api.example/mcp/graphql'),
      serviceClientId: 'mcp',
      serviceClientSecret: 'private',
      fetchImpl,
    })
    const first = {
      call_id: crypto.randomUUID(),
      occurred_at: new Date().toISOString(),
    } as McpCallSummary
    delivery.begin(first.call_id, first.occurred_at)
    await delivery.deliverCalls([first])
    const second = {
      call_id: crypto.randomUUID(),
      occurred_at: new Date().toISOString(),
    } as McpCallSummary
    delivery.begin(second.call_id, second.occurred_at)
    await delivery.deliverCalls([second])
    expect(delivery.health()).toMatchObject({
      state: 'failed',
      failed_count: 1,
      acknowledged_count: 1,
      confirmed_until: first.occurred_at,
    })
    expect(fetchImpl).toHaveBeenCalledTimes(3)
    expect(warn).toHaveBeenCalledWith('mcp_insights_delivery_failed', { calls: 1, failures: 1 })
  } finally {
    warn.mockRestore()
  }
})

it('binds only diagnostic authentication and writes to the independent endpoint', async () => {
  const fetchImpl = vi.fn<typeof fetch>(async (url, init) => {
    if (String(url).endsWith('/token')) {
      expect(new URLSearchParams(init?.body as URLSearchParams).get('resource')).toBe(
        'https://console.example/mcp-calls',
      )
      return Response.json({ access_token: 'service', expires_in: 300, scope: 'mcp:observe' })
    }
    expect(String(url)).toBe('https://console.example/mcp-calls')
    return new Response(null, { status: 204 })
  })
  const delivery = createMcpInsightsDelivery({
    tokenEndpoint: new URL('https://auth.example/token'),
    phoenixEndpoint: new URL('https://business.example/mcp/graphql'),
    diagnosticEndpoint: new URL('https://console.example/mcp-calls'),
    serviceClientId: 'mcp',
    serviceClientSecret: 'private',
    fetchImpl,
  })
  const call = {
    call_id: crypto.randomUUID(),
    occurred_at: new Date().toISOString(),
  } as McpCallSummary
  delivery.begin(call.call_id, call.occurred_at)
  await delivery.deliverCalls([call])
  expect(delivery.health().state).toBe('healthy')
  expect(fetchImpl).toHaveBeenCalledTimes(2)
})

it('rejects credential-bearing, queried, fragmented and insecure remote diagnostic URLs', () => {
  for (const url of [
    'https://user:secret@console.example/calls',
    'https://console.example/calls?q=1',
    'https://console.example/calls#hash',
    'http://console.example/calls',
  ]) {
    expect(() =>
      createMcpInsightsDelivery({
        tokenEndpoint: new URL('https://auth.example/token'),
        phoenixEndpoint: new URL('https://business.example/graphql'),
        diagnosticEndpoint: new URL(url),
        serviceClientId: 'mcp',
        serviceClientSecret: 'private',
      }),
    ).toThrow('Invalid MCP diagnostic endpoint')
  }
})
