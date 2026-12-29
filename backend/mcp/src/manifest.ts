import { CAPABILITY_REGISTRY } from './registry.ts'

export const TOOL_MANIFEST = CAPABILITY_REGISTRY.filter(
  (capability) => capability.exposure === 'direct',
).map((capability) => ({
  ...capability,
  annotations: { readOnlyHint: capability.effect === 'read' },
}))

export const HOSTED_OAUTH_SCOPES = [
  ...new Set(
    TOOL_MANIFEST.flatMap((tool) =>
      tool.channels.flatMap((entry) => (entry.name === 'hosted_oauth' ? entry.oauthScopes : [])),
    ),
  ),
]
