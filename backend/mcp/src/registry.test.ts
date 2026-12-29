import { expect, it } from 'vitest'

import { TOOL_MANIFEST } from './manifest.ts'
import operations from '../../../packages/contracts/operations/operations.generated.json' with {type:'json'}

it('derives the catalog from all approved roots and no additional operation', () => {
  expect(TOOL_MANIFEST.map(tool => tool.operation)).toEqual(Object.keys(operations))
  expect(new Set(TOOL_MANIFEST.map(tool => tool.name)).size).toBe(TOOL_MANIFEST.length)
  for (const tool of TOOL_MANIFEST) {
    expect(tool.annotations.readOnlyHint).toBe(tool.effect === 'read')
    expect(tool.defaultSelection).toBeTruthy()
  }
})

it('declares hosted OAuth only for reads and keeps manual-only writes free of OAuth scopes', () => {
  for (const tool of TOOL_MANIFEST) {
    const channels = tool.channels.map(({ name }) => name)
    expect(channels).toEqual(
      tool.effect === 'read' ? ['manual_stdio', 'hosted_oauth'] : ['manual_stdio'],
    )

    for (const channel of tool.channels) {
      expect(channel.oauthScopes).toEqual(channel.name === 'hosted_oauth' ? ['mcp:read'] : [])
      expect(channel.clientFlags.length).toBe(tool.effect === 'write' ? 1 : 0)
      expect(channel.originFlags.length).toBe(tool.effect === 'write' ? 1 : 0)
    }

    expect(tool.requiredActions.length).toBe(tool.scope === 'identity' ? 0 : 1)
  }
})
