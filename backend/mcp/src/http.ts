import { WebStandardStreamableHTTPServerTransport } from '@modelcontextprotocol/sdk/server/webStandardStreamableHttp.js'
import { isJSONRPCRequest, type RequestInfo } from '@modelcontextprotocol/sdk/types.js'

import type { GraphqlClient } from './client.ts'
import { createDiscoveryExperiment, runSchema, sourcesName } from './discovery.ts'
import { observeMcpCall, type McpCallObservation, type McpInsightsOptions } from './insights.ts'
import { createServer } from './server.ts'
import { createToolHandlers } from './tools.ts'

export async function executeMcpRequest(
  request: Request,
  graphql: GraphqlClient,
  insights?: McpInsightsOptions,
  discoveryExperiment: boolean | 'summary' | 'full' = false,
): Promise<Response> {
  const calls = insights ? new Map<RequestInfo, McpCallObservation>() : undefined
  const handlers = createToolHandlers(graphql, { channel: 'hosted_oauth' })
  const discovery = discoveryExperiment
    ? createDiscoveryExperiment(
        graphql,
        handlers,
        discoveryExperiment === 'full' ? 'full' : 'summary',
      )
    : undefined
  const server = createServer(handlers, calls, insights?.feedback, discovery)
  const transport = new WebStandardStreamableHTTPServerTransport({ enableJsonResponse: true })
  try {
    await server.connect(transport)
    if (calls) {
      const receive = transport.onmessage
      transport.onmessage = (message, extra) => {
        let requestInfo: RequestInfo | undefined
        if (
          isJSONRPCRequest(message) &&
          message.method === 'tools/call' &&
          typeof message.params?.name === 'string' &&
          extra?.requestInfo
        ) {
          try {
            const entry = message.params.name
            const rawInput = message.params.arguments
            const run =
              discovery && entry === 'run_query' ? runSchema.safeParse(rawInput) : undefined
            const protocol =
              discovery && entry === 'find_queries'
                ? 'find_queries'
                : run?.success
                  ? 'run_query'
                  : undefined
            const target = run?.success ? sourcesName : entry
            const input = run?.success
              ? { ...run.data.input, community: run.data.community }
              : rawInput
            const observation = observeMcpCall(
              target,
              input,
              insights?.release,
              Boolean(insights?.feedback),
              protocol,
            )
            if (observation) {
              insights?.begin?.(observation.identity.call_id, observation.identity.occurred_at)
              // A private context per message provides the association for both single and batch requests.
              requestInfo = { ...extra.requestInfo }
              calls.set(requestInfo, observation)
            }
          } catch {
            console.warn('mcp_insights_observation_failed')
          }
        }
        return receive?.(message, requestInfo ? { ...extra, requestInfo } : extra)
      }
    }
    const response = await transport.handleRequest(request)
    response.headers.set('Cache-Control', 'no-store')
    return response
  } finally {
    await server.close()
    if (insights && calls?.size) {
      try {
        insights.collect([...calls.values()].map((call) => call.finish()))
      } catch {
        console.warn('mcp_insights_collection_failed', { calls: calls.size })
      }
    }
  }
}
