import { CAPABILITY_REGISTRY } from './registry.ts'

export const TOOL_MANIFEST = CAPABILITY_REGISTRY.filter(
  (capability) => capability.exposure === 'direct',
).map((capability) => ({
  ...capability,
  annotations: { readOnlyHint: capability.effect === 'read' },
}))
