import { WebStandardStreamableHTTPServerTransport } from '@modelcontextprotocol/sdk/server/webStandardStreamableHttp.js'
import { isJSONRPCRequest, type RequestInfo } from '@modelcontextprotocol/sdk/types.js'

import type { GraphqlClient } from './client.ts'
import { createDiscoveryExperiment } from './discovery.ts'
import { observeMcpCall, type McpCallObservation, type McpInsightsOptions } from './insights.ts'
import { createServer } from './server.ts'
import { createToolHandlers } from './tools.ts'

export async function executeMcpRequest(
  request: Request,
  graphql: GraphqlClient,
  insights?: McpInsightsOptions,
  discoveryExperiment = false,
): Promise<Response> {
  const calls = insights ? new Map<RequestInfo, McpCallObservation>() : undefined
  const handlers = createToolHandlers(graphql)
  const discovery = discoveryExperiment ? createDiscoveryExperiment(graphql, handlers) : undefined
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
            const observation = observeMcpCall(
              message.params.name,
              message.params.arguments,
              insights?.release,
              Boolean(insights?.feedback),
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
