import { afterEach, expect, it, vi } from 'vitest'

import type { GraphqlClient } from './client.ts'
import { createFeedbackReferences, type McpFeedbackPayload } from './feedback.ts'
import { executeMcpRequest } from './http.ts'
import { createMcpInsightsDelivery } from './insights-delivery.ts'
import type { McpCallSummary, McpInsightsOptions } from './insights.ts'

const issuer = 'https://mcp.groupher.test'
const consent = {
  userId: 'test-internal-user',
  credentialId: 'test-internal-credential',
  clientId: 'test-internal-client',
  authorizationId: 'test-internal-authorization',
}
const report = 'send_feedback'
const overview = 'analysis_trends_overview'
const category = 'missing_capability'
const seed = 'isolated-fixture-proof-seed'
const callId = '811f93bd-13b1-4ad8-a63d-e9dd53984e70'

function message(method: string, params?: object) {
  return new Request(issuer, {
    method: 'POST',
    headers: {
      accept: 'application/json, text/event-stream',
      'content-type': 'application/json',
    },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
  })
}

function call(graphql: GraphqlClient, insights: McpInsightsOptions, tool: string, args: object) {
  return executeMcpRequest(
    message('tools/call', { name: tool, arguments: args }),
    graphql,
    insights,
  )
}

async function toolResult(response: Promise<Response>) {
  const body = await (await response).json()
  return body.result
}

afterEach(() => vi.restoreAllMocks())

it('offers references and allowlisted intent only while enabled, with no business traffic from feedback', async () => {
  const bind = createFeedbackReferences(seed, issuer)
  const delivery = vi.fn(async (_payload: McpFeedbackPayload) => 'accepted' as const)
  const feedback = bind(consent, async () => true, delivery)
  const data = {
    analysisTrendsOverview: {
      status: 'ok',
      range: { days: 7, startAt: '0', endAt: '604800000' },
      summary: { pageviews: { value: 42 }, visitors: { value: 12 } },
    },
  }
  const graphql = {
    query: vi.fn().mockResolvedValueOnce({authorizedCommunities:[{capabilities:['analysis.web.read']}]})
      .mockResolvedValueOnce({authorizedCommunities:[{capabilities:['analysis.web.read']}]})
      .mockResolvedValueOnce(data).mockResolvedValueOnce(data),
  }
  const collect = vi.fn<(calls: readonly McpCallSummary[]) => void>()
  const insights = { collect, feedback }

  const previousTools = await toolResult(
    executeMcpRequest(message('tools/list'), graphql, { collect }),
  )
  expect(previousTools.tools.map((tool: { name: string }) => tool.name)).not.toContain(report)
  const tools = await toolResult(executeMcpRequest(message('tools/list'), graphql, insights))
  expect(
    tools.tools.find((tool: { name: string }) => tool.name === overview).inputSchema.properties
      .intent.enum,
  ).toEqual(['view', 'compare', 'inspect'])
  expect(
    tools.tools.find((tool: { name: string }) => tool.name === report).inputSchema
      .additionalProperties,
  ).toBe(false)

  const selection = 'status range { days startAt endAt } summary { pageviews { value } visitors { value } }'
  const prior = await toolResult(call(graphql, { collect }, overview, { community: 'home', selection }))
  expect(JSON.parse(prior.content[0].text)).toEqual(data)
  const success = await toolResult(
    call(graphql, insights, overview, { community: 'home', intent: 'compare', selection }),
  )
  const { callRef, ...result } = JSON.parse(success.content[0].text)
  const [summary] = collect.mock.calls[1][0]
  expect(result).toEqual(data)
  expect(graphql.query.mock.calls[3][1]).toEqual({ community: 'home' })
  expect(summary).toMatchObject({
    intent: 'compare',
    feedback_subject: expect.stringMatching(/^[a-f0-9]{64}$/),
  })
  expect(callRef).toEqual(expect.any(String))
  expect(callRef).not.toContain(summary.call_id)
  expect(callRef).not.toContain(consent.credentialId)
  expect(callRef).not.toContain(summary.feedback_subject)

  const invalid = await toolResult(
    call(graphql, insights, report, { callRef, category, text: 'private data' }),
  )
  expect(invalid.isError).toBe(true)
  expect(delivery).not.toHaveBeenCalled()
  const submitted = await toolResult(call(graphql, insights, report, { callRef, category }))
  expect(submitted.isError).toBeUndefined()
  expect(JSON.parse(submitted.content[0].text)).toEqual({ status: 'accepted', retryable: false })
  expect(delivery).toHaveBeenCalledExactlyOnceWith({
    category,
    call_id: summary.call_id,
    feedback_subject: summary.feedback_subject,
  })
  expect(graphql.query).toHaveBeenCalledTimes(4)
  expect(collect).toHaveBeenCalledTimes(2)
})

it('rejects expired or modified references, other consents and inactive bindings before delivery', async () => {
  const bind = createFeedbackReferences(seed, issuer)
  const lifecycle = vi.fn().mockResolvedValue(true)
  const delivery = vi.fn(async (_payload: McpFeedbackPayload) => 'accepted' as const)
  const feedback = bind(consent, lifecycle, delivery)
  const { reference } = await feedback.issue(callId)
  const attempted = (callRef: string) => ({ callRef, category }) as const
  const wrongConsent = bind({ ...consent, authorizationId: 'other-auth' }, lifecycle, delivery)
  const otherIssuer = createFeedbackReferences(seed, issuer + '.other')(
    consent,
    lifecycle,
    delivery,
  )
  expect(await wrongConsent.submit(attempted(reference))).toBe('invalid_reference')
  expect(await otherIssuer.submit(attempted(reference))).toBe('invalid_reference')

  const pieces = reference.split('.')
  pieces[3] = (pieces[3][0] === 'a' ? 'b' : 'a') + pieces[3].slice(1)
  expect(await feedback.submit(attempted(pieces.join('.')))).toBe('invalid_reference')

  const issuanceTime = vi.spyOn(Date, 'now').mockReturnValue(Date.now() - 25 * 60 * 60 * 1000)
  const expired = await feedback.issue(callId)
  issuanceTime.mockRestore()
  expect(await feedback.submit(attempted(expired.reference))).toBe('invalid_reference')
  expect(lifecycle).not.toHaveBeenCalled()
  expect(delivery).not.toHaveBeenCalled()

  lifecycle
    .mockResolvedValueOnce(false)
    .mockRejectedValueOnce(new Error('private provider failure'))
  expect(await feedback.submit(attempted(reference))).toBe('invalid_reference')
  expect(await feedback.submit(attempted(reference))).toBe('unavailable')
  expect(delivery).not.toHaveBeenCalled()
  expect(lifecycle).toHaveBeenCalledTimes(2)
})

it('rejects arbitrary intent before tool execution and skips reporting upstream failures', async () => {
  const bind = createFeedbackReferences(seed, issuer)
  const feedback = bind(
    consent,
    async () => true,
    async () => 'unavailable',
  )
  const graphql = {
    query: vi.fn().mockResolvedValue({
      analysisTrendsOverview: { status: 'unavailable', range: null, summary: null },
    }),
  }
  const collect = vi.fn<(calls: readonly McpCallSummary[]) => void>()
  const insights = { collect, feedback }
  const invalid = await toolResult(
    call(graphql, insights, overview, { community: 'home', intent: 'free text' }),
  )
  expect(invalid.isError).toBe(true)
  expect(graphql.query).not.toHaveBeenCalled()
  expect(collect.mock.calls[0][0][0]).toMatchObject({
    result: 'rejected',
    failure_stage: 'parameter',
  })
  expect(collect.mock.calls[0][0][0].intent).toBeUndefined()
  const unavailable = await toolResult(
    call(graphql, insights, overview, { community: 'home', intent: 'view', selection: 'status' }),
  )
  expect(JSON.parse(unavailable.content[0].text).callRef).toBeUndefined()
  expect(collect.mock.calls[1][0][0]).toMatchObject({ result: 'unavailable', intent: 'view' })
  expect(collect.mock.calls[1][0][0].feedback_subject).toBeUndefined()
})

it('delivers only the allowlist with the Monitor scope and reports pending, duplicate and limits', async () => {
  const fetchImpl = vi
    .fn()
    .mockResolvedValueOnce(
      Response.json({ access_token: 'fixture-token', scope: 'mcp:observe', expires_in: 60 }),
    )
  for (const status of [409, 201, 200, 404, 429, 503]) {
    fetchImpl.mockResolvedValueOnce(new Response(null, { status }))
  }
  const { deliverFeedback } = createMcpInsightsDelivery({
    tokenEndpoint: new URL('https://auth.test/oauth2/token'),
    phoenixEndpoint: new URL('https://phoenix.test/mcp/graphql'),
    serviceClientId: 'fixture',
    serviceClientSecret: 'fixture-secret',
    fetchImpl,
  })
  const bind = createFeedbackReferences(seed, issuer)
  const feedback = bind(consent, async () => true, deliverFeedback)
  const { reference, subject } = await feedback.issue(callId)

  for (const outcome of [
    'pending',
    'accepted',
    'duplicate',
    'invalid_reference',
    'rate_limited',
    'unavailable',
  ]) {
    expect(await feedback.submit({ callRef: reference, category })).toBe(outcome)
  }
  const [[, tokenRequest], ...writes] = fetchImpl.mock.calls
  expect(Object.fromEntries(tokenRequest.body)).toEqual({
    grant_type: 'client_credentials',
    resource: 'https://phoenix.test/internal/monitor/mcp-calls',
    scope: 'mcp:observe',
  })
  expect(writes).toHaveLength(6)
  for (const [url, request] of writes) {
    expect(url.href).toBe('https://phoenix.test/internal/monitor/mcp-feedbacks')
    expect(request.redirect).toBe('manual')
    expect(request.headers.Authorization).toBe('Bearer fixture-token')
    expect(JSON.parse(request.body)).toEqual({
      call_id: callId,
      feedback_subject: subject,
      category,
    })
  }
})
