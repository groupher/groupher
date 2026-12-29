#!/usr/bin/env bun
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js'

import { createGraphqlClient } from './client.ts'
import { loadConfig } from './config.ts'
import { createServer } from './server.ts'
import { createToolHandlers } from './tools.ts'

async function main() {
  const config = loadConfig()
  const client = createGraphqlClient(config)
  const server = createServer(
    createToolHandlers(client, { channel: 'manual_stdio', environment: process.env }),
  )

  await server.connect(new StdioServerTransport())
}

main().catch((error: unknown) => {
  const message = error instanceof Error ? error.message : String(error)
  console.error(`[groupher-mcp] ${message}`)
  process.exit(1)
})
