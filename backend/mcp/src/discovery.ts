import { z } from 'zod'

import { McpGraphqlError, unavailable, type GraphqlClient } from './client.ts'
import type { PhoenixObservation } from './insights.ts'
const DISCOVERY_DOCUMENT = 'query McpCommunityCapabilities($community: String!) { mcpCommunityCapabilities(community: $community) }'
import { CAPABILITY_REGISTRY } from './registry.ts'
import type { ToolHandlers } from './tools.ts'

export const sourcesName = 'analysis_trend_sources'
const sources = CAPABILITY_REGISTRY.find(({ name }) => name === sourcesName)


const { community: _community, ...sourceShape } = sources?.inputSchema ?? {}
const inputSchema = z.strictObject(sourceShape)
const community = z.string().min(1)
const domain = z.enum(['community', 'content', 'ticket', 'docs', 'analysis', 'activity', 'review'])
const terms = [
  '流量来源',
  '用户从哪里来',
  '哪些渠道带来流量',
  '渠道',
  '流量',
  'where are our visitors coming from',
  'traffic sources',
]

export const findSchema = z.strictObject({
  community,
  domain: domain.optional(),
  query: z.string().trim().min(1).max(100).optional(),
  limit: z.number().int().min(1).max(10).optional(),
  detail: z.enum(['summary', 'full']).optional(),
  name: z.string().min(1).optional(),
  cursor: z.string().min(1).optional(),
})

export const runSchema = z.strictObject({
  community,
  name: z.literal(sourcesName),
  input: inputSchema,
})

const summary = {
  name: sourcesName,
  domain: 'analysis',
  description: sources?.description ?? "",
  requiredInputs: ['dimension'],
}
const definition = {
  ...summary,
  readOnly: true,
  inputSchema: z.toJSONSchema(inputSchema, { io: 'input' }),
  resultDescription:
    'Read analysisTrendSources.status and items. An unavailable status is not an empty result.',
  example: { dimension: 'CHANNEL' },
}
const publicContract = JSON.stringify({
  revision: 1,
  find: z.toJSONSchema(findSchema, { io: 'input' }),
  run: z.toJSONSchema(runSchema, { io: 'input' }),
  definition,
  terms,
})
const permissionKeys = sources?.requiredActions ?? []
const permissionsSchema = z.object({ mcpCommunityCapabilities: z.array(z.string()) })

export function createDiscoveryExperiment(
  graphql: GraphqlClient,
  handlers: ToolHandlers,
  mode: 'summary' | 'full' = 'summary',
) {
  if (!sources) throw new Error("Discovery requires analysisTrendSources")
  const version = crypto.subtle
    .digest('SHA-256', new TextEncoder().encode(mode + publicContract))
    .then((bytes) =>
      Array.from(new Uint8Array(bytes), (byte) => byte.toString(16).padStart(2, '0')).join(''),
    )

  return {
    async find(input: z.infer<typeof findSchema>, observation?: PhoenixObservation) {
      const { name, detail, query, domain, limit, cursor, community } = input
      const exact = name !== undefined
      if (
        (mode === 'full' && (exact || detail !== undefined)) ||
        (exact && (detail !== 'full' || query || domain || limit !== undefined || cursor)) ||
        (!exact && ((!query && !domain) || detail === 'full'))
      ) {
        throw new McpGraphqlError('Invalid discovery parameters.', 400, 'INVALID_INPUT')
      }
      const data = await graphql.query<unknown>(DISCOVERY_DOCUMENT, { community }, observation)
      const permissions = permissionsSchema.safeParse(data)
      if (!permissions.success) throw unavailable('invalid_response')
      if (cursor)
        throw new McpGraphqlError('Restart discovery from the first page.', 400, 'INVALID_CURSOR')

      const allowed = permissionKeys.every((key) =>
        permissions.data.mcpCommunityCapabilities.includes(key),
      )
      const normalized = query?.toLowerCase().replace(/\s+/g, ' ')
      const matches =
        (domain === undefined || domain === 'analysis') &&
        (!normalized ||
          sourcesName === normalized ||
          summary.description.toLowerCase().includes(normalized) ||
          terms.some((term) => normalized.includes(term)))

      const item = exact
        ? name === sourcesName
          ? definition
          : undefined
        : matches
          ? summary
          : undefined
      return { registryVersion: await version, items: allowed && item ? [item] : [] }
    },

    run(input: z.infer<typeof runSchema>, observation?: PhoenixObservation) {
      return handlers.execute(
        sourcesName,
        { ...input.input, community: input.community },
        observation,
      )
    },
  }
}
