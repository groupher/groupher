import { McpServer } from '@modelcontextprotocol/sdk/server/mcp.js'
import { ListToolsRequestSchema, type RequestInfo, type Tool } from '@modelcontextprotocol/sdk/types.js'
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

function toolError(error: unknown, effect: 'read' | 'write' = 'read') {
  const message =
    error instanceof McpGraphqlError
      ? error.code
        ? `${error.message} (${error.code})`
        : error.message
      : 'MCP request failed. Please retry.'

  return {
    isError: true,
    content: [
      {
        type: 'text' as const,
        text:
          effect === 'write' && !(error instanceof McpGraphqlError && (error.code === 'COMMAND_FAILED' || error.code === 'COMMAND_REJECTED' || error.status === 403 || error.status === 401))
            ? `${message} If retrying an uncertain write, reuse the same commandId.`
            : message,
      },
    ],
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
  manifest: typeof TOOL_MANIFEST = TOOL_MANIFEST,
) {
  const server = new McpServer({
    name: 'groupher',
    version: '0.1.0',
  })

  const registered: (Tool & { actions: string[] })[] = []
  const schemaFor = (value: z.ZodType) => z.toJSONSchema(value, {io: 'input'}) as Tool['inputSchema']
  for (const tool of manifest) {
    if (!handlers.allows(tool)) continue
    if (discovery && tool.name === sourcesName) continue
    const report = supportsFeedback(tool.name) ? feedback : undefined
    const inputSchema = tool.validateInput(report ? { intent: feedbackIntent.optional() } : {})
    registered.push({
      name: tool.name,
      title: tool.title,
      description: report ? tool.description + feedbackDescription : tool.description,
      inputSchema: schemaFor(inputSchema),
      annotations: tool.annotations,
      actions: tool.requiredActions,
    })
    server.registerTool(
      tool.name,
      {
        title: tool.title,
        description: report ? tool.description + feedbackDescription : tool.description,
        inputSchema,
        annotations: tool.annotations,
      },
      async (input, extra) => {
        const call = extra.requestInfo && calls?.get(extra.requestInfo)
        const { intent, ...variables } = input
        if (report) call?.recordIntent(intent as z.infer<typeof feedbackIntent> | undefined)
        let value: unknown
        try {
          value = await handlers.executeRegistered(tool.name, variables, call?.phoenix)
          call?.success(value)
        } catch (error) {
          call?.failure(error)
          return toolError(error, tool.effect)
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

  server.server.setRequestHandler(ListToolsRequestSchema, async () => {
    const capabilities = await handlers.capabilities()
    const tools = registered.filter(tool => tool.actions.every(action => capabilities.has(action)))
      .map(({ actions: _, ...tool }) => tool)
    if (discovery && capabilities.has('analysis.web.read')) {
      tools.push(
        {name:'find_queries', title:'Find queries', description:'Discover permitted read-only queries for a community.', inputSchema:schemaFor(findSchema), annotations:{readOnlyHint:true}},
        {name:'run_query', title:'Run query', description:'Run a registered read-only community query.', inputSchema:schemaFor(runSchema), annotations:{readOnlyHint:true}},
      )
    }
    if (feedback && registered.some(tool => supportsFeedback(tool.name) && tool.actions.every(action => capabilities.has(action)))) {
      tools.push({name:'send_feedback', title:'Report a missing Groupher capability', description:'Optionally report a missing capability once for the original call. Provide only the call reference and category.', inputSchema:schemaFor(feedbackInput), annotations:{readOnlyHint:false}})
    }
    return {tools}
  })
  return server
}
