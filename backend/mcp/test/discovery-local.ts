import assert from 'node:assert/strict'
import { fileURLToPath } from 'node:url'

import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js'
import { StreamableHTTPClientTransport } from '@modelcontextprotocol/sdk/client/streamableHttp.js'
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js'

import { createGraphqlClient } from '../src/client.ts'
import { createDiscoveryExperiment, sourcesName } from '../src/discovery.ts'
import { executeMcpRequest } from '../src/http.ts'
import { createServer } from '../src/server.ts'
import { createToolHandlers } from '../src/tools.ts'

const { MCP_TEST_ENDPOINT, MCP_TEST_TOKEN, MCP_TEST_COMMUNITY } = process.env
assert(MCP_TEST_ENDPOINT && MCP_TEST_TOKEN && MCP_TEST_COMMUNITY)
const graphql = createGraphqlClient({ endpoint: MCP_TEST_ENDPOINT, token: MCP_TEST_TOKEN })
const handlers = createToolHandlers(graphql)
const mode = process.argv[2]

if (mode === 'server') {
  await createServer(
    handlers,
    undefined,
    undefined,
    createDiscoveryExperiment(graphql, handlers),
  ).connect(new StdioServerTransport())
} else {
  const client = new Client({ name: 'groupher-discovery-test', version: '1' })
  const args = { community: MCP_TEST_COMMUNITY }
  try {
    await client.connect(
      process.argv[3] === 'stdio'
        ? new StdioClientTransport({
            command: process.execPath,
            args: [fileURLToPath(import.meta.url), 'server'],
            env: { MCP_TEST_ENDPOINT, MCP_TEST_TOKEN, MCP_TEST_COMMUNITY },
          })
        : new StreamableHTTPClientTransport(new URL('http://localhost/'), {
            fetch: (input, init) =>
              executeMcpRequest(new Request(input, init), graphql, undefined, true),
          }),
    )

    const { tools } = await client.listTools()
    const names = tools.map(({ name }) => name)
    if (mode === 'revoked') assert.deepEqual(names.sort(), ['authorized_communities', 'session_state'])
    if (mode !== 'revoked') for (const name of ['find_queries', 'run_query']) {
      assert.equal(tools.find((tool) => tool.name === name)?.annotations?.readOnlyHint, true)
    }
    if (mode !== 'revoked') assert(names.includes('find_queries') && names.includes('run_query'))
    assert(!names.includes(sourcesName))

    const find = () =>
      client.callTool({ name: 'find_queries', arguments: { ...args, query: '流量来源' } })
    const run = () =>
      client.callTool({
        name: 'run_query',
        arguments: { ...args, name: sourcesName, input: { dimension: 'CHANNEL' } },
      })

    if (mode === 'quotas') {
      const invalid = await client.callTool({
        name: 'run_query',
        arguments: {
          ...args,
          name: sourcesName,
          input: { dimension: 'CHANNEL', community: 'unexpected' },
        },
      })
      assert(invalid.isError)
    }

    if (mode === 'quotas') {
      const found = await find()
      assert(!found.isError)
      assert.match(JSON.stringify(found), /analysis_trend_sources/)
      const discoveryLimited = await find()
      assert(discoveryLimited.isError)
      assert.match(JSON.stringify(discoveryLimited), /rate limit reached/)

      const executed = await run()
      assert(!executed.isError)
      assert.match(JSON.stringify(executed), /analysisTrendSources/)
    } else if (mode === 'business-first') {
      assert(!(await run()).isError)
      const businessLimited = await run()
      assert(businessLimited.isError)
      assert.match(JSON.stringify(businessLimited), /rate limit reached/)
      assert(!(await find()).isError)
    } else if (mode === 'revoked') {
      const denied = await run()
      assert(denied.isError)
      assert.doesNotMatch(JSON.stringify(denied), /rate limit reached/)
      const discoveryDenied = await find()
      assert(discoveryDenied.isError)
    } else {
      assert.equal(mode, 'discover')
      const detail = await client.callTool({
        name: 'find_queries',
        arguments: { ...args, name: sourcesName, detail: 'full' },
      })
      assert(!detail.isError)
      assert.match(JSON.stringify(detail), /inputSchema/)
      assert.doesNotMatch(JSON.stringify(detail), /McpAnalysisTrendSources|analysis.web.read/)
    }
  } finally {
    await client.close()
  }
}
