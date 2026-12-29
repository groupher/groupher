import { describe, expect, it } from 'vitest'

import { loadConfig } from './config.ts'

describe('loadConfig', () => {
  it('appends the dedicated MCP path to an origin', () => {
    expect(
      loadConfig({ GROUPHER_ENDPOINT: 'http://127.0.0.1:4000', GROUPHER_MCP_TOKEN: 'mcp_test' }),
    ).toEqual({
      endpoint: 'http://127.0.0.1:4000/mcp/graphql',
      token: 'mcp_test',
    })
  })

  it('keeps an explicit MCP endpoint', () => {
    expect(
      loadConfig({
        GROUPHER_ENDPOINT: 'https://api.example.com/mcp/graphql',
        GROUPHER_MCP_TOKEN: 'mcp_test',
      }).endpoint,
    ).toBe('https://api.example.com/mcp/graphql')
  })

  it('requires both endpoint and credential', () => {
    expect(() => loadConfig({})).toThrow('GROUPHER_ENDPOINT is required')
    expect(() => loadConfig({ GROUPHER_ENDPOINT: 'http://127.0.0.1:4000' })).toThrow(
      'GROUPHER_MCP_TOKEN is required',
    )
  })
})
