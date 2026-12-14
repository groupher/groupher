import type { McpFeedbackPayload, McpFeedbackResult } from './feedback.ts'
import type { McpCallSummary } from './insights.ts'

const scope = 'mcp:observe'
const maxConcurrentWrites = 8
const tokenRefreshBufferMs = 30_000

interface Options {
  tokenEndpoint: URL
  phoenixEndpoint: URL
  serviceClientId: string
  serviceClientSecret: string
  fetchImpl?: typeof fetch
}

export function createMcpInsightsDelivery({
  tokenEndpoint,
  phoenixEndpoint,
  serviceClientId,
  serviceClientSecret,
  fetchImpl = fetch,
}: Options) {
  const endpoint = new URL('/internal/observer/mcp-calls', phoenixEndpoint)
  const feedbackEndpoint = new URL('/internal/observer/mcp-feedbacks', phoenixEndpoint)
  const authentication = btoa(
    `${encodeURIComponent(serviceClientId)}:${encodeURIComponent(serviceClientSecret)}`,
  )
  let cached: { token: string; refreshAt: number } | undefined

  function send(url: URL, authorization: string, body: string | URLSearchParams) {
    return fetchImpl(url, {
      method: 'POST',
      headers: {
        Authorization: authorization,
        ...(typeof body === 'string' && { 'Content-Type': 'application/json' }),
      },
      redirect: 'manual',
      signal: AbortSignal.timeout(3000),
      body,
    })
  }

  async function serviceToken() {
    if (cached && Date.now() < cached.refreshAt) return cached.token
    const start = Date.now()
    const response = await send(
      tokenEndpoint,
      `Basic ${authentication}`,
      new URLSearchParams({ grant_type: 'client_credentials', resource: endpoint.href, scope }),
    )
    if (!response.ok) return
    const payload = (await response.json()) as {
      access_token?: unknown
      expires_in?: unknown
      scope?: unknown
    } | null
    if (typeof payload?.access_token !== 'string' || payload.scope !== scope) return
    if (typeof payload.expires_in === 'number' && Number.isFinite(payload.expires_in)) {
      cached = {
        token: payload.access_token,
        refreshAt: start + payload.expires_in * 1000 - tokenRefreshBufferMs,
      }
    }
    return payload.access_token
  }

  async function deliverCalls(calls: readonly McpCallSummary[]) {
    let failures = calls.length
    try {
      const token = await serviceToken()
      if (token) {
        for (let start = 0; start < calls.length; start += maxConcurrentWrites) {
          const batch = calls.slice(start, start + maxConcurrentWrites)
          const responses = await Promise.allSettled(
            batch.map((call) => send(endpoint, `Bearer ${token}`, JSON.stringify(call))),
          )
          if (
            cached?.token === token &&
            responses.some((entry) => entry.status === 'fulfilled' && entry.value.status === 401)
          ) {
            cached = undefined
          }
          failures -= responses.filter(
            (entry) => entry.status === 'fulfilled' && entry.value.ok,
          ).length
        }
      }
    } catch {
      // Diagnostics must not disclose provider errors or invoke the tool again.
    }
    if (failures > 0)
      console.warn('mcp_insights_delivery_failed', { calls: calls.length, failures })
  }

  async function deliverFeedback(payload: McpFeedbackPayload): Promise<McpFeedbackResult> {
    const token = await serviceToken()
    if (!token) return 'unavailable'

    // The calls resource issues the Observer audience accepted by both ingest routes.
    const response = await send(feedbackEndpoint, `Bearer ${token}`, JSON.stringify(payload))
    if (response.status === 401 && cached?.token === token) cached = undefined
    switch (response.status) {
      case 201:
        return 'accepted'
      case 200:
        return 'duplicate'
      case 404:
        return 'invalid_reference'
      case 409:
        return 'pending'
      case 429:
        return 'rate_limited'
      default:
        return 'unavailable'
    }
  }

  return { deliverCalls, deliverFeedback }
}
