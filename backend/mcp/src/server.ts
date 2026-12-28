import { McpServer } from '@modelcontextprotocol/sdk/server/mcp.js'
import type { RequestInfo } from '@modelcontextprotocol/sdk/types.js'
import { z } from 'zod'

import { McpGraphqlError } from './client.ts'
import { findSchema, runSchema, sourcesName, type createDiscoveryExperiment } from './discovery.ts'
import {
  feedbackDescription,
  feedbackInput,
  feedbackIntent,
  supportsFeedback,
  type McpFeedbackOptions,
} from './feedback.ts'
import type { McpCallObservation } from './insights.ts'
import { TOOL_MANIFEST } from './manifest.ts'
import type { ToolHandlers } from './tools.ts'

function toolError(error: unknown) {
  const message =
    error instanceof McpGraphqlError
      ? error.code
        ? `${error.message} (${error.code})`
        : error.message
      : 'MCP request failed. Please retry.'

  return {
    isError: true,
    content: [{ type: 'text' as const, text: message }],
  }
}

function jsonResult(value: unknown) {
  return {
    content: [{ type: 'text' as const, text: JSON.stringify(value) }],
  }
}

export function createServer(
  handlers: ToolHandlers,
  calls?: ReadonlyMap<RequestInfo, McpCallObservation>,
  feedback?: McpFeedbackOptions,
  discovery?: ReturnType<typeof createDiscoveryExperiment>,
) {
  const server = new McpServer({
    name: 'groupher',
    version: '0.1.0',
  })

  for (const tool of TOOL_MANIFEST) {
    if (discovery && tool.name === sourcesName) continue
    const report = supportsFeedback(tool.name) ? feedback : undefined
    const inputSchema = z.object(
      report ? { ...tool.inputSchema, intent: feedbackIntent.optional() } : tool.inputSchema,
    )
    server.registerTool(
      tool.name,
      {
        title: tool.title,
        description: report ? tool.description + feedbackDescription : tool.description,
        inputSchema: tool.strictInput ? inputSchema.strict() : inputSchema,
        annotations: tool.annotations,
      },
      async (input, extra) => {
        const call = extra.requestInfo && calls?.get(extra.requestInfo)
        if (report) call?.recordIntent(input.intent)
        let value: unknown
        try {
          value = await handlers.execute(tool.name, input, call?.phoenix)
          call?.success(value)
        } catch (error) {
          call?.failure(error)
          return toolError(error)
        }
        try {
          if (call && report && value && typeof value === 'object' && !Array.isArray(value)) {
            const callRef = await call.issueFeedbackReference(report).catch(() => {
              console.warn('mcp_feedback_reference_failed')
            })
            if (callRef) return jsonResult({ ...value, callRef })
          }
          return jsonResult(value)
        } catch (error) {
          call?.deliveryFailed()
          return toolError(error)
        }
      },
    )
  }

  if (discovery) {
    server.registerTool(
      'find_queries',
      {
        description: 'Discover permitted read-only queries for a community.',
        inputSchema: findSchema,
        annotations: { readOnlyHint: true },
      },
      async (input, extra) => {
        const call = extra.requestInfo && calls?.get(extra.requestInfo)
        try {
          const value = await discovery.find(input, call?.phoenix)
          call?.success(value)
          return jsonResult(value)
        } catch (error) {
          call?.failure(error)
          return toolError(error)
        }
      },
    )
    server.registerTool(
      'run_query',
      {
        description: 'Run a registered read-only community query.',
        inputSchema: runSchema,
        annotations: { readOnlyHint: true },
      },
      async (input, extra) => {
        const call = extra.requestInfo && calls?.get(extra.requestInfo)
        try {
          const value = await discovery.run(input, call?.phoenix)
          call?.success(value)
          return jsonResult(value)
        } catch (error) {
          call?.failure(error)
          return toolError(error)
        }
      },
    )
  }

  if (feedback) {
    server.registerTool(
      'send_feedback',
      {
        title: 'Report a missing Groupher capability',
        description:
          'Optionally report a missing capability once for the original call. Provide only the call reference and category.',
        inputSchema: feedbackInput,
        annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true },
      },
      async (input) => {
        const status = await feedback.submit(input)
        return {
          ...jsonResult({
            status,
            retryable:
              status === 'pending' || status === 'unavailable' || status === 'rate_limited',
          }),
          ...(status !== 'accepted' && status !== 'duplicate' && { isError: true }),
        }
      },
    )
  }

  return server
}
