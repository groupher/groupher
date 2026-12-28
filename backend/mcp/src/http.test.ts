import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { StreamableHTTPClientTransport } from '@modelcontextprotocol/sdk/client/streamableHttp.js'
import { expect, it } from 'vitest'

import { createGraphqlClient } from './client.ts'
import { executeMcpRequest } from './http.ts'

const url = new URL('http://localhost/')
it('discovers all tools and uses only the backend credential bound to each request', async () => {
  const backendCredentials: string[] = []
  const fetchBackend: typeof fetch = async (_input, init) => {
    const token = new Headers(init?.headers).get('authorization')
    backendCredentials.push(token ?? '')
    return Response.json({
      data: { sessionState: { isValid: true, user: { login: token?.slice(7) } } },
    })
  }

  await Promise.all(
    ['alice', 'bob'].map(async (login) => {
      const client = new Client({ name: 'test', version: '1' })
      try {
        await client.connect(
          new StreamableHTTPClientTransport(url, {
            fetch: (input, init) =>
              executeMcpRequest(
                new Request(input, init),
                createGraphqlClient({
                  endpoint: 'http://phoenix/mcp/graphql',
                  token: login,
                  fetchImpl: fetchBackend,
                }),
              ),
          }),
        )
        expect((await client.listTools()).tools).toHaveLength(6)
        const rejected = await client.callTool({
          name: 'list_authorized_communities',
          arguments: { userId: 'another-user' },
        })
        expect(rejected.isError).toBe(true)

        const result = await client.callTool({ name: 'current_user', arguments: {} })
        expect(result.content).toEqual([{ type: 'text', text: JSON.stringify({ login }) }])
      } finally {
        await client.close()
      }
    }),
  )

  expect(backendCredentials.sort()).toEqual(['Bearer alice', 'Bearer bob'])
})
