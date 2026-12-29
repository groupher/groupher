import { expect, it, vi } from 'vitest'
import type { GraphqlClient } from './client.ts'
import { createDiscoveryExperiment, sourcesName } from './discovery.ts'
import { createToolHandlers } from './tools.ts'

it('returns the named definition in full discovery while preserving summary and permission filtering', async () => {
  const query = vi.fn().mockResolvedValue({ mcpCommunityCapabilities: ['analysis.web.read'] })
  const graphql = { query } as unknown as GraphqlClient
  const handlers = createToolHandlers(graphql)
  const summary = createDiscoveryExperiment(graphql, handlers)
  const full = createDiscoveryExperiment(graphql, handlers, 'full')
  const search = { community: 'xx', query: 'traffic sources' }
  const detail = { community: 'xx', name: sourcesName, detail: 'full' as const }
  const result = await full.find(search)
  expect(result.items).toEqual((await summary.find(detail)).items)
  expect(result.items[0]).toMatchObject({
    inputSchema: expect.any(Object),
    resultDescription: expect.any(String),
    example: { dimension: 'CHANNEL' },
  })
  expect((await summary.find(search)).items[0]).not.toHaveProperty('inputSchema')
  await expect(full.find(detail)).rejects.toThrow()
  expect((await full.find({ ...search, query: 'unrelated' })).items).toEqual([])
  query.mockResolvedValue({ mcpCommunityCapabilities: [] })
  expect((await full.find(search)).items).toEqual([])
})
