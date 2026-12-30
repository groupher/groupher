import { realpathSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

import { Server } from '@modelcontextprotocol/sdk/server/index.js'
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js'
import { CallToolRequestSchema, ListToolsRequestSchema } from '@modelcontextprotocol/sdk/types.js'

import { readVerifications } from '../../../../../scripts/verification/reader.mjs'
import { matchedEstimate } from '../verification-dependencies.ts'
import { bindHub } from './binding.ts'
import { tools } from './contract.ts'
import { createQueries } from './query.ts'

async function main() {
  const root = realpathSync(fileURLToPath(new URL('../../../../../', import.meta.url)))
  if (process.argv.length !== 2 || realpathSync(process.cwd()) !== root) throw new Error()
  const binding = await bindHub(root)
  const query = createQueries({
    ...binding,
    estimate: (detail, path) => matchedEstimate(root, detail, path),
    records: (id, attempt) => readVerifications(root, { id, attempt }),
  })
  const server = new Server(
    { name: 'groupher-dev-hub', version: '3.4.0' },
    { capabilities: { tools: {} } },
  )
  server.setRequestHandler(ListToolsRequestSchema, () => ({ tools }))
  server.setRequestHandler(CallToolRequestSchema, async ({ params }, extra) => {
    const result = await query(params.name, params.arguments ?? {}, extra.signal)
    return {
      content: [{ type: 'text', text: JSON.stringify(result) }],
      ...(result.error ? { isError: true } : {}),
    }
  })
  await server.connect(
    new StdioServerTransport(process.stdin, process.stdout, { maxBufferSize: 65536 }),
  )
}
main().catch(() => {
  console.error('Dev Hub MCP 宿主绑定失败')
  process.exitCode = 1
})
