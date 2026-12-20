import { readFileSync } from 'node:fs'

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

// 同一份真实Worker报告也由Phoenix的Job回归读取；只平移时间，不注入coverage。
const frontierFixtures = JSON.parse(
  readFileSync(new URL('../test/fixtures/producer-window-frontiers.json', import.meta.url), 'utf8'),
) as Array<{
  state: 'pending' | 'failed'
  offset: number
  until: string
  report: import('./producer-health.ts').ProducerHealthReport
}>

for (const fixture of frontierFixtures) {
  it(`exports the shared window contract for ${fixture.state} at end ${fixture.offset}s`, async () => {
    vi.useFakeTimers()
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
    try {
      vi.setSystemTime(new Date(fixture.report.started_at))
      let accepted = true
      const fetchImpl = vi.fn<typeof fetch>(async (url) =>
        String(url).endsWith('/token')
          ? Response.json({ access_token: 'service', expires_in: 86400, scope: 'mcp:observe' })
          : new Response(null, { status: accepted ? 204 : 503 }),
      )
      const delivery = createMcpInsightsDelivery({
        tokenEndpoint: new URL('https://auth.example/token'),
        phoenixEndpoint: new URL('https://api.example/mcp/graphql'),
        serviceClientId: 'mcp',
        serviceClientSecret: 'private',
        fetchImpl,
      })
      const first = {
        call_id: 'acknowledged',
        occurred_at: fixture.report.started_at,
      } as McpCallSummary
      delivery.begin(first.call_id, first.occurred_at)
      await delivery.deliverCalls([first])
      vi.setSystemTime(new Date(fixture.report.confirmed_until))
      const calls = Array.from(
        { length: 6 },
        (_, index) =>
          ({
            call_id: `in-flight-${index}`,
            occurred_at: new Date(
              Date.parse(fixture.report.confirmed_until) + (index === 0 ? 0 : 1000),
            ).toISOString(),
          }) as McpCallSummary,
      )
      for (const call of calls) {
        vi.setSystemTime(new Date(call.occurred_at))
        delivery.begin(call.call_id, call.occurred_at)
      }
      if (fixture.state === 'failed') {
        accepted = false
        await delivery.deliverCalls(calls)
      }
      vi.setSystemTime(new Date(fixture.report.observed_at))
      const report = delivery.health()
      expect({ ...report, producer_id: fixture.report.producer_id }).toEqual(fixture.report)
      expect(report.state).toBe(fixture.state)
      expect(Date.parse(report.confirmed_until) - Date.parse(fixture.until)).toBe(
        fixture.offset * 1000,
      )
      // 不增加投递重试；当前pending不曾发送，failed只尝试一次。
      expect(fetchImpl).toHaveBeenCalledTimes(fixture.state === 'failed' ? 8 : 2)
    } finally {
      warn.mockRestore()
      vi.useRealTimers()
    }
  })
}

it('keeps the older in-flight group in the frontier when a newer normal call is delivered first', async () => {
  vi.useFakeTimers()
  try {
    const old = Date.parse('2026-01-01T09:44:00Z')
    vi.setSystemTime(old - 60_000)
    const delivery = createMcpInsightsDelivery({
      tokenEndpoint: new URL('https://auth.example/token'),
      phoenixEndpoint: new URL('https://api.example/mcp/graphql'),
      serviceClientId: 'mcp',
      serviceClientSecret: 'private',
      fetchImpl: vi.fn<typeof fetch>(async (url) =>
        String(url).endsWith('/token')
          ? Response.json({ access_token: 'service', expires_in: 86400, scope: 'mcp:observe' })
          : new Response(null, { status: 204 }),
      ),
    })
    delivery.health()
    vi.setSystemTime(old)
    const delayed = Array.from(
      { length: 6 },
      (_, index) =>
        ({
          call_id: `delayed-${index}`,
          occurred_at: new Date(old).toISOString(),
        }) as McpCallSummary,
    )
    for (const call of delayed) delivery.begin(call.call_id, call.occurred_at)
    vi.setSystemTime(Date.parse('2026-01-01T10:29:00Z'))
    const newer = {
      call_id: 'newer',
      occurred_at: new Date(Date.now()).toISOString(),
    } as McpCallSummary
    delivery.begin(newer.call_id, newer.occurred_at)
    await delivery.deliverCalls([newer])
    expect(delivery.health()).toMatchObject({
      state: 'pending',
      pending_count: 6,
      acknowledged_count: 1,
      confirmed_until: new Date(old).toISOString(),
    })
    await delivery.deliverCalls(delayed)
    expect(delivery.health()).toMatchObject({
      state: 'healthy',
      pending_count: 0,
      acknowledged_count: 7,
      confirmed_until: new Date(Date.now()).toISOString(),
    })
  } finally {
    vi.useRealTimers()
  }
})
