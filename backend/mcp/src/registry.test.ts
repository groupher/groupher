import { expect, it } from 'vitest'

import { TOOL_MANIFEST } from './manifest.ts'
import { OPERATIONS } from './operations.generated.ts'
import { buildCapabilityRegistry, CAPABILITY_REGISTRY, DISCOVERY_INDEX } from './registry.ts'

it('derives the six direct tools from the Phoenix bindings without exposing discovery', () => {
  expect(DISCOVERY_INDEX).toEqual([])
  expect(TOOL_MANIFEST.map(({ name }) => name)).toEqual([
    'current_user',
    'list_authorized_communities',
    'community_analysis_overview',
    'community_analysis_pages',
    'community_analysis_sources',
    'community_analysis_traffic',
  ])

  for (const tool of TOOL_MANIFEST) {
    expect(tool.annotations.readOnlyHint).toBe(true)
    expect(tool.document).toBe(OPERATIONS[tool.operation].document)
    expect(tool.permissions).toEqual(OPERATIONS[tool.operation].permissions)
  }
})

it('rejects missing bindings, duplicate names and duplicate operations', () => {
  const [first, second, ...rest] = CAPABILITY_REGISTRY
  expect(() => buildCapabilityRegistry([first, ...rest])).toThrow('Unbound Phoenix operations')
  expect(() => buildCapabilityRegistry([first, { ...second, name: first.name }, ...rest])).toThrow(
    'Duplicate MCP capability',
  )
  expect(() =>
    buildCapabilityRegistry([first, { ...second, operation: first.operation }, ...rest]),
  ).toThrow('Duplicate Phoenix operation binding')
})

it('rejects a binding whose declared scope disagrees with its permissions', () => {
  const [identity, ...rest] = CAPABILITY_REGISTRY
  expect(() => buildCapabilityRegistry([{ ...identity, scope: 'community' }, ...rest])).toThrow(
    'Capability scope does not match Phoenix permissions',
  )
})

it('rejects an identity capability marked discoverable at runtime', () => {
  const [identity, ...rest] = CAPABILITY_REGISTRY
  const invalid = { ...identity, exposure: 'discoverable' } as (typeof CAPABILITY_REGISTRY)[number]
  expect(() => buildCapabilityRegistry([invalid, ...rest])).toThrow(
    'Invalid discovery scope or effect',
  )
})
