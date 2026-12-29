import { afterEach, expect, it, vi } from 'vitest'

import { createGraphqlClient } from './client.ts'
import { executeMcpRequest } from './http.ts'
import { createMcpInsightsDelivery } from './insights-delivery.ts'
import type { McpCallSummary, PhoenixObservation } from './insights.ts'

const tool = 'analysis_trend_pages'
const externalId = '12345678-1234-4000-8000-123456789abc'

function message(id: number, dimension: string, name = tool) {
  return {
    jsonrpc: '2.0',
    id,
    method: 'tools/call',
    params: {
      name,
      arguments: name === 'session_state'
        ? { selection:'isValid user { login }' }
        : {
          community: 'client-supplied-community',
          days: 7,
          ...(name === 'analysis_trend_pages' || name === 'analysis_trend_sources' ? {dimension} : {}),
          selection: name === 'analysis_trends_overview'
            ? 'status range { days startAt endAt } summary { pageviews { value } visitors { value } }'
            : name === 'analysis_trend_traffic'
              ? 'status timezone cells { weekday hour visitors visits views } error { code }'
              : 'status items { value label metrics { visitors visits views } } error { code }',
        },
    },
  }
}

function request(body: object | object[]) {
  return new Request('https://worker.test/', {
    method: 'POST',
    headers: {
      accept: 'application/json, text/event-stream',
      'content-type': 'application/json',
      'x-request-id': externalId,
      'x-groupher-monitor-login': 'client-supplied-login',
    },
    body: JSON.stringify(body),
  })
}

function client(fetchImpl: typeof fetch) {
  return createGraphqlClient({
    endpoint: 'https://phoenix.test/mcp/graphql',
    token: 'test-credential-for-phoenix',
    requestId: externalId,
    fetchImpl,
  })
}

function backendResponse(results: unknown, status = 200) {
  return Response.json(results, {
    status,
    headers: {
      'x-request-id': 'phoenix-request-safe',
      'x-groupher-monitor-login': 'verified-login',
      'x-groupher-monitor-community': 'verified-community',
      'x-groupher-monitor-community-id': '98123',
      'x-groupher-api-release': 'api-fixture',
    },
  })
}

afterEach(() => vi.restoreAllMocks())

it('captures each known tool in a mixed batch, including refusal before the SDK callback', async () => {
  const begin = vi.fn()
  const fetchBackend = vi.fn<typeof fetch>(async (_url, init) => {
    expect(begin).toHaveBeenCalled()
    const body = JSON.parse(init?.body as string)
    if (body.variables.dimension === 'PATH') {
      return backendResponse({
        data: {
          analysisTrendPages: { status: 'ok', items: [], error: null, values: ['discard-me'] },
        },
      })
    }
    return backendResponse({ errors: [{ message: 'phx-only-error', extensions: { code: 4353 } }] })
  })
  const collect = vi.fn<(calls: readonly McpCallSummary[]) => void>()
  const response = await executeMcpRequest(
    request([
      message(1, 'REFERRER'),
      message(2, 'PATH'),
      message(3, 'TITLE'),
      message(4, 'ENTRY', 'unknown_tool'),
    ]),
    client(fetchBackend),
    { collect, begin, release: 'mcp-fixture' },
  )
  expect(response.status).toBe(200)
  expect(await response.json()).toEqual([
    expect.objectContaining({ id: 1, result: expect.objectContaining({ isError: true }) }),
    expect.objectContaining({
      id: 2,
      result: { content: [{ type: 'text', text: expect.any(String) }] },
    }),
    expect.objectContaining({ id: 3, result: expect.objectContaining({ isError: true }) }),
    expect.objectContaining({ id: 4, result: expect.objectContaining({ isError: true }) }),
  ])
  expect(begin).toHaveBeenCalledTimes(3)
  expect(fetchBackend).toHaveBeenCalledTimes(2)
  expect(collect).toHaveBeenCalledOnce()
  const [invalid, success, denied] = collect.mock.calls[0][0]
  expect(collect.mock.calls[0][0]).toHaveLength(3)
  expect(new Set([invalid.call_id, success.call_id, denied.call_id]).size).toBe(3)
  expect(invalid).toMatchObject({
    result: 'rejected',
    failure_stage: 'parameter',
    failure_field: 'dimension',
    error_code: 'invalid_enum',
    transport: 'http',
    summary: {
      days: 7,
      received: 'REFERRER',
      allowed: ['ENTRY', 'EXIT', 'PATH', 'QUERY', 'TITLE'],
    },
    mcp_release: 'mcp-fixture',
  })
  expect(invalid.request_id).toBeUndefined()
  expect(invalid.login).toBeUndefined()
  expect(invalid.community_slug).toBeUndefined()
  expect(invalid.community_id).toBeUndefined()
  expect(success).toMatchObject({
    result: 'success',
    upstream_result: 'success',
    request_id: 'phoenix-request-safe',
    login: 'verified-login',
    community_slug: 'verified-community',
    community_id: '98123',
    api_release: 'api-fixture',
    summary: { days: 7, dimension: 'PATH' },
  })
  expect(denied).toMatchObject({
    result: 'rejected',
    failure_stage: 'authorization',
    error_code: 'permission_denied',
    upstream_result: 'rejected',
    summary: { days: 7, dimension: 'TITLE' },
  })
  expect(JSON.stringify(collect.mock.calls)).not.toMatch(
    /discard-me|client-supplied|phx-only-error|test-credential/,
  )
})

it('assigns fresh IDs when the caller repeats HTTP and JSON-RPC IDs, and omits arbitrary strings', async () => {
  const graphql = client(vi.fn())
  const collect = vi.fn<(calls: readonly McpCallSummary[]) => void>()
  for (let attempt = 0; attempt < 2; attempt++) {
    const response = await executeMcpRequest(request(message(1, 'sensitive free text')), graphql, {
      collect,
    })
    expect(response.status).toBe(200)
  }
  const first = collect.mock.calls[0][0][0]
  const second = collect.mock.calls[1][0][0]
  expect(first.call_id).not.toBe(second.call_id)
  expect(first.summary?.received).toBeUndefined()
  expect(first.summary?.allowed).toHaveLength(5)
  expect(JSON.stringify(collect.mock.calls)).not.toContain('sensitive free text')
})

it('captures all messages in the fixed 80 success, 15 invalid dimension and 5 authorization samples', async () => {
  const calls: McpCallSummary[] = []
  const fetchBackend = vi.fn<typeof fetch>(async (_url, init) => {
    const { variables } = JSON.parse(init?.body as string)
    return variables.dimension === 'TITLE'
      ? backendResponse({ errors: [{ extensions: { code: 4353 } }] }, 403)
      : backendResponse({ data: { analysisTrendPages: { status: 'ok', items: [], error: null } } })
  })
  const samples = Array.from({ length: 100 }, (_, id) =>
    message(id, id < 80 ? 'PATH' : id < 95 ? 'REFERRER' : 'TITLE'),
  )
  for (let start = 0; start < samples.length; start += 20) {
    const batch = samples.slice(start, start + 20)
    const response = await executeMcpRequest(request(batch), client(fetchBackend), {
      collect: (items) => calls.push(...items),
    })
    expect(await response.json()).toHaveLength(batch.length)
  }
  expect(calls).toHaveLength(100)
  expect(new Set(calls.map(({ call_id }) => call_id)).size).toBe(100)
  expect(calls.filter(({ result }) => result === 'success')).toHaveLength(80)
  expect(calls.filter(({ error_code }) => error_code === 'permission_denied')).toHaveLength(5)
  const failedAtValidation = calls.filter(({ error_code }) => error_code === 'invalid_enum')
  expect(failedAtValidation).toHaveLength(15)
  expect(
    failedAtValidation.every(({ request_id, login, community_slug }) =>
      [request_id, login, community_slug].every((value) => value === undefined),
    ),
  ).toBe(true)
  expect(fetchBackend).toHaveBeenCalledTimes(85)
})

it('keeps the reply if Insights is disabled or the capture fails, and identifies an unknown timeout', async () => {
  const fetchBackend = vi.fn().mockRejectedValue(new DOMException('hidden', 'TimeoutError'))
  const makeRequest = () => request(message(1, 'PATH'))
  const expected = await executeMcpRequest(makeRequest(), client(fetchBackend))
  const collect = vi.fn<(calls: readonly McpCallSummary[]) => void>(() => {
    throw new Error('private error')
  })
  const warnings = vi.spyOn(console, 'warn').mockImplementation(() => undefined)
  const observed = await executeMcpRequest(makeRequest(), client(fetchBackend), { collect })
  expect(await observed.json()).toEqual(await expected.json())
  expect(fetchBackend).toHaveBeenCalledTimes(2)
  expect(collect.mock.calls[0][0][0]).toMatchObject({
    result: 'unknown',
    failure_stage: 'execution',
    error_code: 'upstream_timeout',
  })
  expect(collect.mock.calls[0][0][0].upstream_result).toBeUndefined()
  expect(warnings).toHaveBeenCalledWith('mcp_insights_collection_failed', { calls: 1 })
})

it.each([
  {
    name: 'timeout after HTTP headers',
    response: () => brokenBody(new DOMException('private timeout', 'TimeoutError')),
    result: 'unknown',
    code: 'upstream_timeout',
  },
  {
    name: 'interrupted response body',
    response: () => brokenBody(new TypeError('private stream error')),
    result: 'unknown',
    code: 'upstream_body_unavailable',
  },
  {
    name: 'malformed JSON',
    response: () => new Response('private invalid payload'),
    result: 'unknown',
    code: 'upstream_invalid_response',
  },
  {
    name: 'JSON null',
    response: () => backendResponse(null),
    result: 'unknown',
    code: 'upstream_invalid_response',
  },
  {
    name: 'JSON without data or GraphQL errors',
    response: () => backendResponse({ errors: ['private invalid error'] }),
    result: 'unknown',
    code: 'upstream_invalid_response',
  },
  {
    name: 'JSON with an empty data object',
    response: () => backendResponse({ data: {} }),
    result: 'unknown',
    code: 'upstream_invalid_response',
  },
  {
    name: 'GraphQL execution error',
    response: () => backendResponse({ errors: [{ message: 'resolver failed' }] }),
    result: 'failed',
    code: 'graphql_error',
  },
  {
    name: 'upstream HTTP 503',
    response: () => backendResponse({}, 503),
    result: 'unavailable',
    code: 'upstream_unavailable',
  },
  {
    name: 'upstream gateway timeout',
    response: () => backendResponse({}, 504),
    result: 'unknown',
    code: 'upstream_timeout',
  },
])('classifies $name using the response body', async ({ response, result, code }) => {
  const collect = vi.fn<(calls: readonly McpCallSummary[]) => void>()
  const reply = await executeMcpRequest(
    request(message(1, 'PATH')),
    client(vi.fn(async () => response())),
    { collect },
  )

  expect(await reply.json()).toMatchObject({ id: 1, result: { isError: true } })
  const [call] = collect.mock.calls[0][0]
  expect(call).toMatchObject({ result, failure_stage: 'execution', error_code: code })
  expect(call.upstream_result).toBe(result === 'failed' ? 'failed' : undefined)
  expect(JSON.stringify(call)).not.toContain('private')
})

function brokenBody(error: Error) {
  return new Response(
    new ReadableStream({
      start(controller) {
        controller.enqueue(new TextEncoder().encode('{"data":'))
      },
      pull(controller) {
        controller.error(error)
      },
    }),
    { headers: { 'x-request-id': 'phoenix-request-safe' } },
  )
}

it('strips unselected fields before serializing a confirmed upstream success', async () => {
  const collect = vi.fn<(calls: readonly McpCallSummary[]) => void>()
  const reply = await executeMcpRequest(
    request(message(1, 'PATH')),
    {
      async query<T>(
        _document: string,
        _variables?: Record<string, unknown>,
        observation?: PhoenixObservation,
      ) {
        observation?.started()
        observation?.responded(backendResponse({}))
        const value = {
          analysisTrendPages: { status: 'ok', items: [], error: null },
          toJSON: () => {
            throw new Error('private serialization error')
          },
        }
        return value as T
      },
    },
    { collect },
  )

  const result = (await reply.json()).result
  expect(result.isError).toBeUndefined()
  expect(JSON.parse(result.content[0].text)).toEqual({
    analysisTrendPages: { status: 'ok', items: [], error: null },
  })
  expect(collect.mock.calls[0][0][0]).toMatchObject({
    result: 'success',
    upstream_result: 'success',
  })
})

it('delivers allowed summaries with the scoped worker service token and reports ingestion failures', async () => {
  const warnings = vi.spyOn(console, 'warn').mockImplementation(() => undefined)
  const fetchImpl = vi
    .fn()
    .mockResolvedValueOnce(
      Response.json({
        access_token: 'synthetic-service-token',
        expires_in: 600,
        scope: 'mcp:observe',
      }),
    )
    .mockResolvedValueOnce(new Response(null, { status: 201 }))
    .mockRejectedValueOnce(new Error('do not log me'))
  const { deliverCalls: deliver } = createMcpInsightsDelivery({
    tokenEndpoint: new URL('https://auth.test/oauth2/token'),
    phoenixEndpoint: new URL('https://phoenix.test/mcp/graphql'),
    serviceClientId: 'fixture',
    serviceClientSecret: 'secret',
    fetchImpl,
  })
  const first: McpCallSummary = {
    call_id: '811f93bd-13b1-4ad8-a63d-e9dd53984e70',
    occurred_at: new Date().toISOString(),
    duration_ms: 1,
    transport: 'http',
    tool,
    result: 'success',
  }
  await deliver([first, { ...first, call_id: 'a854262f-ad23-423b-bdc4-d13eeb42424e' }])
  expect(fetchImpl).toHaveBeenCalledTimes(3)
  expect(fetchImpl.mock.calls[0][0].href).toBe('https://auth.test/oauth2/token')
  expect(Object.fromEntries(fetchImpl.mock.calls[0][1].body)).toEqual({
    grant_type: 'client_credentials',
    resource: 'https://phoenix.test/internal/monitor/mcp-calls',
    scope: 'mcp:observe',
  })
  expect(fetchImpl.mock.calls[1][0].href).toBe('https://phoenix.test/internal/monitor/mcp-calls')
  expect(fetchImpl.mock.calls[1][1].headers.Authorization).toBe('Bearer synthetic-service-token')
  expect(fetchImpl.mock.calls[1][1].redirect).toBe('manual')
  expect(JSON.parse(fetchImpl.mock.calls[1][1].body)).toEqual(first)
  expect(warnings).toHaveBeenCalledWith('mcp_insights_delivery_failed', { calls: 2, failures: 1 })
  fetchImpl.mockResolvedValueOnce(new Response(null, { status: 204 }))
  await deliver([first])
  expect(fetchImpl).toHaveBeenCalledTimes(4)
  expect(fetchImpl.mock.calls[3][0].href).toBe('https://phoenix.test/internal/monitor/mcp-calls')
})

const overview = {
  status: 'ok',
  range: { days: 7, startAt: '0', endAt: '604800000' },
  summary: { pageviews: { value: 0 }, visitors: { value: 0 } },
}

const counts = { visitors: 1, visits: 2, views: 3 }
const row = { value: 'home', label: 'Home', metrics: counts }
const cell = { ...counts, weekday: 6, hour: 23 }

it.each([
  {
    name: 'session_state',
    nested: [],
    root: 'sessionState',
    valid: { isValid: true, user: { login: 'alice' } },
    malformed: { isValid: true, user: { login: 1 } },
  },
  {
    name: 'analysis_trends_overview',
    root: 'analysisTrendsOverview',
    nested: ['startAt', 'endAt'].map((key) => ({
      ...overview,
      range: { ...overview.range, [key]: 'not-a-time' },
    })),
    valid: overview,
    malformed: { status: 'ok', summary: {} },
  },
  {
    name: 'analysis_trend_pages',
    root: 'analysisTrendPages',
    nested: [
      { value: { x: 1 } },
      { label: ['x'] },
      { metrics: { ...counts, visits: 'invalid' } },
    ].map((change) => ({ status: 'ok', items: [{ ...row, ...change }], error:null })),
    valid: { status: 'ok', items: [], error: null },
    malformed: { status: 'ok', items: [1] },
  },
  {
    name: 'analysis_trend_sources',
    root: 'analysisTrendSources',
    nested: [{ status: 'ok', items: [{ ...row, metrics: { ...counts, views: 1.5 } }], error:null }],
    valid: { status: 'ok', items: [], error: null },
    malformed: { status: 'ok', items: {} },
  },
  {
    name: 'analysis_trend_traffic',
    root: 'analysisTrendTraffic',
    nested: [{ weekday: 'nine' }, { hour: '42' }].map((change) => ({
      status: 'ok',
      timezone: 'UTC',
      cells: [{ ...cell, ...change }], error:null,
    })),
    valid: { status: 'ok', timezone: 'UTC', cells: [], error: null },
    malformed: { status: 'ok', cells: 1 },
  },
])(
  'checks the operation result before counting $name or issuing feedback',
  async ({ name, root, valid, malformed, nested }) => {
    const dimension = name === 'analysis_trend_sources' ? 'REFERRER' : 'PATH'
    const feedback = {
      issue: vi.fn(async () => ({ reference: 'ref', subject: 'a'.repeat(64) })),
      submit: vi.fn(async () => 'accepted' as const),
    }
    const run = async (data: object) => {
      const collect = vi.fn<(calls: readonly McpCallSummary[]) => void>()
      const response = await executeMcpRequest(
        request(message(1, dimension, name)),
        client(async () => backendResponse({ data })),
        { collect, feedback },
      )
      return { summary: collect.mock.calls[0][0][0], result: (await response.json()).result }
    }

    for (const data of [
      { other: true },
      { [root]: 1 },
      { [root]: malformed },
      ...nested.map((value) => ({ [root]: value })),
    ]) {
      const { result, summary } = await run(data)
      expect(result.isError).toBe(true)
      expect(summary).toMatchObject({
        result: 'unknown',
        failure_stage: 'execution',
        error_code: 'upstream_invalid_response',
      })
      expect(summary.upstream_result).toBeUndefined()
      expect(summary.feedback_subject).toBeUndefined()
    }

    if (name !== 'session_state') {
      const unavailable = Object.fromEntries(Object.keys(valid).map((key) => [key, null]))
      const { summary } = await run({ [root]: { ...unavailable, status: 'unavailable' } })
      expect(summary).toMatchObject({ result: 'unavailable', upstream_result: 'unavailable' })
    }
    expect(feedback.issue).not.toHaveBeenCalled()

    const { summary, result } = await run({ [root]: valid })
    expect(summary).toMatchObject({ result: 'success', upstream_result: 'success' })
    const eligible = ['analysis_trends_overview', 'analysis_trend_pages'].includes(name)
    expect(feedback.issue).toHaveBeenCalledTimes(eligible ? 1 : 0)
    expect(JSON.parse(result.content[0].text).callRef).toBe(eligible ? 'ref' : undefined)

    if (name === 'analysis_trend_pages' || name === 'analysis_trend_sources') {
      const populated = await run({
        [root]: {
          status: 'ok',
          error: null,
          items: [
            { ...row, metrics: { ...counts, bounceRate: null, visitDuration: null } },
            {
              value: null,
              label: null,
              metrics: { ...counts, bounceRate: null, visitDuration: null },
            },
          ],
        },
      })
      expect(populated.summary.result).toBe('success')
    }
    if (name === 'analysis_trend_traffic') {
      const populated = await run({
        [root]: {
          status: 'ok',
          timezone: 'UTC',
          error: null,
          cells: [cell, { ...cell, weekday: 0, hour: 0 }],
        },
      })
      expect(populated.summary.result).toBe('success')
    }
    if (name === 'analysis_trends_overview') {
      const partial = await run({ [root]: { ...overview, status: 'partial' } })
      expect(partial.summary.result).toBe('success')
    }
  },
)

it('independent diagnostic authentication failure leaves the successful tool result and execution count intact', async () => {
  const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
  const fetchBackend = vi.fn<typeof fetch>(async () =>
    backendResponse({
      data: { analysisTrendPages: { status: 'ok', items: [], error: null, values: [] } },
    }),
  )
  const fetchDiagnostic = vi.fn<typeof fetch>(async () => new Response(null, { status: 400 }))
  const delivery = createMcpInsightsDelivery({
    tokenEndpoint: new URL('https://auth.example/token'),
    phoenixEndpoint: new URL('https://phoenix.test/mcp/graphql'),
    diagnosticEndpoint: new URL('https://unregistered-console.example/calls'),
    serviceClientId: 'mcp',
    serviceClientSecret: 'private',
    fetchImpl: fetchDiagnostic,
  })
  const writes: Promise<void>[] = []
  try {
    const response = await executeMcpRequest(request(message(1, 'PATH')), client(fetchBackend), {
      begin: delivery.begin,
      collect: (calls) => {
        writes.push(delivery.deliverCalls(calls))
      },
    })
    expect(response.status).toBe(200)
    expect(await response.json()).toMatchObject({ result: { content: [{ type: 'text' }] } })
    await Promise.all(writes)
    expect(fetchBackend).toHaveBeenCalledTimes(1)
    expect(fetchDiagnostic).toHaveBeenCalledTimes(1)
    expect(delivery.health()).toMatchObject({
      state: 'failed',
      failed_count: 1,
      acknowledged_count: 0,
    })
  } finally {
    warn.mockRestore()
  }
})
