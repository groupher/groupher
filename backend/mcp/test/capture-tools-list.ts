import { fileURLToPath } from 'node:url'

import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js'
import { StreamableHTTPClientTransport } from '@modelcontextprotocol/sdk/client/streamableHttp.js'
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js'

import type { McpFeedbackOptions } from '../src/feedback.ts'
import { executeMcpRequest } from '../src/http.ts'
import { createServer } from '../src/server.ts'
import { createToolHandlers } from '../src/tools.ts'

const graphql = {
  async query(): Promise<never> {
    throw new Error('tools/list must not reach Phoenix')
  },
}
const feedback: McpFeedbackOptions = {
  async issue() {
    throw new Error('tools/list must not issue feedback references')
  },
  async submit() {
    throw new Error('tools/list must not submit feedback')
  },
}

if (process.argv[2] === '--stdio-fixture') {
  await createServer(createToolHandlers(graphql), undefined, feedback).connect(
    new StdioServerTransport(),
  )
} else {
  const results = []
  for (const enabled of [false, true]) {
    for (const channel of ['stdio', 'http'] as const) {
      const client = new Client({ name: 'groupher-tools-list-baseline', version: '1' })
      try {
        await client.connect(
          channel === 'stdio'
            ? new StdioClientTransport({
                command: process.execPath,
                args: enabled
                  ? [fileURLToPath(import.meta.url), '--stdio-fixture']
                  : [fileURLToPath(new URL('../src/index.ts', import.meta.url))],
                env: { GROUPHER_ENDPOINT: 'http://127.0.0.1:1', GROUPHER_MCP_TOKEN: 'fixture' },
              })
            : new StreamableHTTPClientTransport(new URL('http://localhost/'), {
                fetch: (input, init) =>
                  executeMcpRequest(
                    new Request(input, init),
                    graphql,
                    enabled ? { feedback, collect() {} } : undefined,
                  ),
              }),
        )
        const result = await client.listTools()
        if (result.nextCursor) throw new Error('Capture must include all pages')
        results.push({ channel, feedback: enabled, result })
      } finally {
        await client.close()
      }
    }
  }
  process.stdout.write(JSON.stringify(results))
}
