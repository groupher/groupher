import { appendFileSync, readFileSync } from 'node:fs'

import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js'
import { z } from 'zod'

import { McpGraphqlError, type GraphqlClient } from '../src/client.ts'
import { createDiscoveryExperiment } from '../src/discovery.ts'
import { TOOL_MANIFEST } from '../src/manifest.ts'
import { parse, Kind } from 'graphql'
import { createServer } from '../src/server.ts'
import { createToolHandlers } from '../src/tools.ts'

const [group, logPath, directorySize = '30'] = process.argv.slice(2)
if (!['A', 'B', 'C'].includes(group) || !logPath || !['30', '162'].includes(directorySize)) {
  throw new Error('Expected experiment group and trace path')
}

const trace = (entry: unknown) => appendFileSync(logPath, JSON.stringify(entry) + '\n')

const graphql: GraphqlClient = {
  async query<T>(document: string, variables?: Record<string, unknown>): Promise<T> {
    const op = parse(document).definitions[0]
    if (op.kind !== Kind.OPERATION_DEFINITION) throw new Error('Invalid operation')
    const field = op.selectionSet.selections[0]
    if (field.kind !== Kind.FIELD) throw new Error('Invalid root')
    const name = field.name.value
    const authorized =
      variables?.community === 'lattice' ||
      name === 'sessionState' ||
      name === 'authorizedCommunities'
    trace({ kind: 'query', name, authorized, dimension: variables?.dimension })
    if (!authorized) throw new McpGraphqlError('Community access denied', 403, '4353')
    const metrics = { visitors: 41, visits: 53, views: 71 }
    const values: Record<string, unknown> = {
      mcpCommunityCapabilities: { mcpCommunityCapabilities: ['analysis.web.read'] },
      authorizedCommunities: {
        authorizedCommunities: [
          { slug: 'lattice', title: 'Lattice', capabilities: ['analysis.web.read'] },
        ],
      },
      sessionState: { sessionState: { isValid: true, user: { login: 'fixture-viewer' } } },
      analysisTrendsOverview: {
        analysisTrendsOverview: {
          status: 'ok',
          range: { days: 7, startAt: '0', endAt: '604800000' },
          summary: { pageviews: { value: 777 }, visitors: { value: 237 } },
        },
      },
      analysisTrendSources: {
        analysisTrendSources: {
          status: 'ok',
          items: [{ value: 'newsletter', label: 'Newsletter', metrics }],
          error: null,
        },
      },
      analysisTrendPages: { analysisTrendPages: { status: 'ok', items: [], error: null } },
      analysisTrendTraffic: {
        analysisTrendTraffic: { status: 'ok', timezone: 'UTC', cells: [], error: null },
      },
    }
    if (!name || !Object.hasOwn(values, name)) throw new Error('Unexpected fixture operation')
    return values[name] as T
  },
}

const handlers = createToolHandlers(graphql)
const discovery =
  group === 'A'
    ? undefined
    : createDiscoveryExperiment(graphql, handlers, group === 'B' ? 'full' : 'summary')
// Keep the model experiment comparable to the five live tools at the 0D baseline.
const baselineOperations = new Set([
  'sessionState',
  'analysisTrendsOverview',
  'analysisTrendPages',
  'analysisTrendSources',
  'analysisTrendTraffic',
])
const manifest = TOOL_MANIFEST.filter(({ operation }) => baselineOperations.has(operation.split('.')[1]))
const server = createServer(handlers, undefined, undefined, discovery, manifest)
const inventory = readFileSync(
  new URL('../../../docs/mcp/roadmap/tool-inventory-baseline.md', import.meta.url),
  'utf8',
).split('## 扩展候选逐项盘点')[1]

for (const line of inventory
  .split('\n')
  .filter((row) => row.startsWith('| `'))
  .slice(0, Number(directorySize) - 5)) {
  const [, rawName, effect, exposure, , , description] = line.split('|').map((part) => part.trim())
  if (exposure === 'H' || exposure === 'M' || (group !== 'A' && exposure === 'D')) continue
  const name = rawName.slice(1, -1)
  server.registerTool(
    name,
    {
      description,
      inputSchema: { community: z.string(), target: z.string().optional() },
      annotations: { readOnlyHint: effect === 'read' },
    },
    async () => ({
      isError: true,
      content: [{ type: 'text', text: 'This fixture has no records for that operation.' }],
    }),
  )
}

const transport = new StdioServerTransport()
const send = transport.send.bind(transport)
const pending = new Map<string | number, string>()
transport.send = async (message) => {
  if ('id' in message) {
    const name = pending.get(message.id)
    if (name === 'find_queries' && 'result' in message) {
      const result = message.result as { isError?: boolean; content?: Array<{ text?: string }> }
      const data = result.isError ? {} : JSON.parse(result.content?.[0]?.text ?? '{}')
      trace({
        kind: 'retrieval',
        names: data.items?.map((item: { name: string }) => item.name) ?? [],
      })
    }
    pending.delete(message.id)
  }
  return send(message)
}
await server.connect(transport)
const receive = transport.onmessage
transport.onmessage = (message) => {
  if ('method' in message && message.method === 'tools/call' && 'id' in message) {
    const params = message.params as { name: string }
    pending.set(message.id, params.name)
    trace({ kind: 'call', name: params.name })
  }
  return receive?.(message)
}
