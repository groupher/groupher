import { z } from 'zod'

import { OPERATIONS } from './operations.generated.ts'

interface CapabilityContract {
  name: string
  title: string
  strictInput?: boolean
  description: string
  inputSchema: z.ZodRawShape
  resultSchema: z.ZodType
  returnedFields: readonly string[]
  operation: keyof typeof OPERATIONS
  variables: (input: Record<string, unknown>) => Record<string, unknown>
  mapResult?: (data: Record<string, unknown>) => unknown
  summaryFields?: readonly ('days' | 'dimension')[]
}

export type CapabilityDefinition = CapabilityContract &
  (
    | { scope: 'identity'; effect: 'read'; exposure: 'direct' }
    | { scope: 'community'; effect: 'read'; exposure: 'direct' | 'discoverable' }
    | { scope: 'community'; effect: 'write'; exposure: 'direct' }
  )

const community = z.string().min(1).describe('Community slug')
const days = z
  .number()
  .int()
  .min(1)
  .max(90)
  .optional()
  .describe('Window size in days (1–90, default 7)')

function analysisVariables(input: Record<string, unknown>) {
  const variables: Record<string, unknown> = { community: input.community }

  if (input.days != null) {
    variables.days = input.days
  }

  return variables
}

function analysisDimensionVariables(input: Record<string, unknown>) {
  return {
    ...analysisVariables(input),
    dimension: input.dimension,
  }
}

// Validate the minimum usable projection before classifying a call or issuing a reference.
const unavailable = z.object({ status: z.literal('unavailable') })
const count = z.int32().nonnegative().nullable()
const counts = z.object({ visitors: count, visits: count, views: count })
const breakdown = z.union([
  unavailable,
  z.object({
    status: z.literal('ok'),
    items: z.array(
      z.object({
        value: z.string().nullish(),
        label: z.string().nullish(),
        metrics: counts.extend({
          bounceRate: z.number().min(0).max(1).nullish(),
          visitDuration: z.number().nullish(),
        }),
      }),
    ),
  }),
])
const metric = z.object({ value: z.number().nullable() })
const milliseconds = z
  .string()
  .regex(/^-?[0-9]+$/)
  .refine((value) => Number.isSafeInteger(Number(value)))
const overview = z.union([
  unavailable,
  z.object({
    status: z.enum(['ok', 'partial']),
    range: z.object({ days: z.int32().positive(), startAt: milliseconds, endAt: milliseconds }),
    summary: z.object({ pageviews: metric, visitors: metric }),
  }),
])
const traffic = z.union([
  unavailable,
  z.object({
    status: z.literal('ok'),
    timezone: z.string(),
    cells: z.array(counts.extend({ weekday: z.int().min(0).max(6), hour: z.int().min(0).max(23) })),
  }),
])

const analysisErrorFields = ['code', 'message', 'section', 'providerStatus'].map(
  (field) => `error.${field}`,
)
const trendItemFields = [
  'status',
  'items.value',
  'items.label',
  'items.metrics.visitors',
  'items.metrics.visits',
  'items.metrics.views',
]

const capabilities: readonly CapabilityDefinition[] = [
  {
    name: 'current_user',
    scope: 'identity',
    effect: 'read',
    exposure: 'direct',
    title: 'Current user',
    description: 'Return the Groupher user bound to this MCP credential.',
    inputSchema: {},
    returnedFields: ['login'],
    resultSchema: z.object({
      sessionState: z.object({
        isValid: z.literal(true),
        user: z.object({ login: z.string().min(1) }),
      }),
    }),
    operation: 'CurrentUser',
    variables: () => ({}),
    mapResult: (data) => {
      const session = data.sessionState as { user?: { login?: string } | null } | null | undefined

      return { login: session?.user?.login ?? null }
    },
  },
  {
    name: 'list_authorized_communities',
    scope: 'identity',
    effect: 'read',
    exposure: 'direct',
    title: 'List authorized communities',
    description: 'List communities and effective capabilities for this MCP credential.',
    operation: 'McpAuthorizedCommunities',
    inputSchema: {},
    strictInput: true,
    variables: () => ({}),
    returnedFields: ['communities.slug', 'communities.title', 'communities.capabilities'],
    resultSchema: z.object({
      mcpAuthorizedCommunities: z.array(
        z.object({ slug: z.string(), title: z.string(), capabilities: z.array(z.string()) }),
      ),
    }),
    mapResult: (data) => ({ communities: data.mcpAuthorizedCommunities }),
  },
  {
    name: 'community_analysis_overview',
    scope: 'community',
    effect: 'read',
    exposure: 'direct',
    title: 'Community analysis overview',
    description:
      'Return the built-in traffic overview for one community, including the reporting window and summary metrics.',
    inputSchema: { community, days },
    summaryFields: ['days'],
    returnedFields: [
      'status',
      'range.days',
      'range.startAt',
      'range.endAt',
      'summary.pageviews.value',
      'summary.visitors.value',
    ].map((field) => `analysisTrendsOverview.${field}`),
    resultSchema: z.object({ analysisTrendsOverview: overview }),
    operation: 'McpAnalysisTrendsOverview',
    variables: analysisVariables,
  },
  {
    name: 'community_analysis_pages',
    scope: 'community',
    effect: 'read',
    exposure: 'direct',
    title: 'Community analysis pages',
    description:
      'Return one page-dimension breakdown for a community. Use PATH, ENTRY, EXIT, TITLE or QUERY.',
    inputSchema: {
      community,
      days,
      dimension: z.enum(['PATH', 'ENTRY', 'EXIT', 'TITLE', 'QUERY']),
    },
    summaryFields: ['days', 'dimension'],
    returnedFields: [
      ...trendItemFields,
      'items.metrics.bounceRate',
      'items.metrics.visitDuration',
      ...analysisErrorFields,
    ].map((field) => `analysisTrendPages.${field}`),
    resultSchema: z.object({ analysisTrendPages: breakdown }),
    operation: 'McpAnalysisTrendPages',
    variables: analysisDimensionVariables,
  },
  {
    name: 'community_analysis_sources',
    scope: 'community',
    effect: 'read',
    exposure: 'direct',
    title: 'Community analysis sources',
    description:
      'Return one traffic-source breakdown for a community. Use REFERRER, CHANNEL or DOMAIN.',
    inputSchema: {
      community,
      days,
      dimension: z.enum(['REFERRER', 'CHANNEL', 'DOMAIN']),
    },
    summaryFields: ['days', 'dimension'],
    returnedFields: [...trendItemFields, ...analysisErrorFields].map(
      (field) => `analysisTrendSources.${field}`,
    ),
    operation: 'McpAnalysisTrendSources',
    resultSchema: z.object({ analysisTrendSources: breakdown }),
    variables: analysisDimensionVariables,
  },
  {
    name: 'community_analysis_traffic',
    scope: 'community',
    effect: 'read',
    exposure: 'direct',
    title: 'Community analysis traffic',
    description:
      'Return the weekly traffic heatmap for a community, grouped by UTC weekday and hour.',
    inputSchema: { community, days },
    summaryFields: ['days'],
    returnedFields: [
      'status',
      'timezone',
      'cells.weekday',
      'cells.hour',
      'cells.visitors',
      'cells.visits',
      'cells.views',
      ...analysisErrorFields,
    ].map((field) => `analysisTrendTraffic.${field}`),
    resultSchema: z.object({ analysisTrendTraffic: traffic }),
    operation: 'McpAnalysisTrendTraffic',
    variables: analysisVariables,
  },
]

export function buildCapabilityRegistry(definitions: readonly CapabilityDefinition[]) {
  const operations = new Set<string>()
  const names = new Set<string>()

  const entries = definitions.map((capability) => {
    const { name, operation, scope, effect, exposure } = capability
    const binding = OPERATIONS[operation]
    if (!binding) throw new Error(`Unknown Phoenix operation: ${operation}`)
    if (names.has(name)) throw new Error(`Duplicate MCP capability: ${name}`)
    if (operations.has(operation))
      throw new Error(`Duplicate Phoenix operation binding: ${operation}`)
    if (scope === 'identity' && (effect as string) !== 'read') {
      throw new Error(`Identity capability cannot write: ${name}`)
    }
    if (exposure === 'discoverable') {
      if (scope !== 'community' || effect !== 'read') {
        throw new Error(`Invalid discovery scope or effect: ${name}`)
      }
    }
    if (binding.permissions.length === 1 ? scope !== 'identity' : scope !== 'community') {
      throw new Error(`Capability scope does not match Phoenix permissions: ${name}`)
    }

    names.add(name)
    operations.add(operation)
    return { ...capability, ...binding }
  })

  if (operations.size !== Object.keys(OPERATIONS).length) {
    throw new Error('Unbound Phoenix operations in MCP registry')
  }
  return entries
}

export const CAPABILITY_REGISTRY = buildCapabilityRegistry(capabilities)
export type Capability = (typeof CAPABILITY_REGISTRY)[number]

export const DISCOVERY_INDEX = CAPABILITY_REGISTRY.filter(
  (capability) => capability.exposure === 'discoverable',
)
