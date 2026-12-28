// Emit the payloads actually sent by the handlers for the Phoenix contract test.
import assert from 'node:assert/strict'

import { z } from 'zod'

import { TOOL_MANIFEST } from '../src/manifest.ts'
import { createToolHandlers } from '../src/tools.ts'

const responses: Record<string, unknown> = {
  list_authorized_communities: { mcpAuthorizedCommunities: [] },
  current_user: { sessionState: { isValid: true, user: { login: 'alice' } } },
  community_analysis_overview: { analysisTrendsOverview: { status: 'unavailable' } },
  community_analysis_pages: { analysisTrendPages: { status: 'ok', items: [] } },
  community_analysis_sources: { analysisTrendSources: { status: 'ok', items: [] } },
  community_analysis_traffic: {
    analysisTrendTraffic: { status: 'ok', timezone: 'UTC', cells: [] },
  },
}

const requests: { tool: string; query: string; variables?: Record<string, unknown> }[] = []
assert.equal(new Set(TOOL_MANIFEST.map((tool) => tool.name)).size, TOOL_MANIFEST.length)
for (const tool of TOOL_MANIFEST) {
  const handlers = createToolHandlers({
    async query<T>(query: string, variables?: Record<string, unknown>) {
      requests.push({ tool: tool.name, query, variables })
      return responses[tool.name] as T
    },
  })
  const dimensions =
    tool.inputSchema.dimension instanceof z.ZodEnum
      ? tool.inputSchema.dimension.options
      : [undefined]
  for (const dimension of dimensions) {
    const input = z
      .object(tool.inputSchema)
      .parse({ community: process.argv[2], days: 7, dimension })
    await handlers.execute(tool.name, input)
  }
}
process.stdout.write(JSON.stringify(requests))
