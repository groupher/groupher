import { readFileSync, writeFileSync } from 'node:fs'
import { isDeepStrictEqual } from 'node:util'

import { z } from 'zod'

import { FEEDBACK_CATEGORIES, feedbackIntent, supportsFeedback } from '../src/feedback.ts'
import { TOOL_MANIFEST } from '../src/manifest.ts'
import { CAPABILITY_REGISTRY } from '../src/registry.ts'

const contractPath = new URL('../../../packages/contracts/mcp/tools.contract.json', import.meta.url)
const monitorContractPath = new URL('../../api/priv/mcp-call-contract.json', import.meta.url)
const tools = TOOL_MANIFEST.map((tool) => {
  const optionalFeedback = supportsFeedback(tool.name)
  const shape = optionalFeedback
    ? { ...tool.inputSchema, intent: feedbackIntent.optional() }
    : tool.inputSchema
  return {
    name: tool.name,
    title: tool.title,
    description: tool.description,
    inputSchema: z.toJSONSchema(tool.strictInput ? z.strictObject(shape) : z.object(shape), {
      io: 'input',
    }),
    returnedFields: optionalFeedback ? [...tool.returnedFields, 'callRef'] : tool.returnedFields,
    permissions: tool.permissions,
    optionalFeedback,
  }
})
const monitorTools = CAPABILITY_REGISTRY.map((tool) => {
  const { properties } = z.toJSONSchema(z.object(tool.inputSchema), { io: 'input' })
  const summary = Object.fromEntries(
    (tool.summaryFields ?? []).map((field) => {
      const property = properties?.[field]
      if (
        typeof property === 'object' &&
        field === 'days' &&
        property.type === 'integer' &&
        typeof property.minimum === 'number' &&
        typeof property.maximum === 'number'
      ) {
        return [field, [property.minimum, property.maximum]]
      }
      if (
        typeof property === 'object' &&
        field === 'dimension' &&
        Array.isArray(property.enum) &&
        property.enum.every((option) => typeof option === 'string')
      ) {
        return [field, property.enum]
      }
      throw new Error(`Invalid summary field in MCP Manifest: ${tool.name}.${field}`)
    }),
  )
  return { tool: tool.name, summary, feedback: supportsFeedback(tool.name) }
})

const contracts = [
  [
    contractPath,
    { tools, feedback: { categories: FEEDBACK_CATEGORIES, intents: feedbackIntent.options } },
  ],
  [monitorContractPath, [...monitorTools, { tool: 'find_queries', summary: {}, feedback: false }]],
] as const

for (const [path, data] of contracts) {
  if (process.argv.includes('--check')) {
    if (!isDeepStrictEqual(JSON.parse(readFileSync(path, 'utf8')), data)) {
      throw new Error(
        `${path.pathname} changed. Run pnpm --filter @groupher/mcp-server generate:tools.`,
      )
    }
  } else {
    writeFileSync(path, JSON.stringify(data, null, 2) + '\n')
  }
}
