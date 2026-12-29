import { z } from 'zod'

export interface ToolManifestEntry {
  name: string
  title: string
  description: string
  inputSchema: z.ZodRawShape
  resultSchema: z.ZodType
  returnedFields: readonly string[]
  permissions: readonly string[]
  document: string
  variables: (input: Record<string, unknown>) => Record<string, unknown>
  mapResult?: (data: Record<string, unknown>) => unknown
  annotations?: { readOnlyHint?: boolean }
  summaryFields?: readonly ('days' | 'dimension')[]
}

const CURRENT_USER_DOCUMENT = `
  query CurrentUser {
    sessionState {
      isValid
      user {
        login
      }
    }
  }
`

const ANALYSIS_OVERVIEW_DOCUMENT = `
  query McpAnalysisTrendsOverview($community: String!, $days: Int) {
    analysisTrendsOverview(community: $community, days: $days) {
      status
      range {
        days
        startAt
        endAt
      }
      summary {
        pageviews {
          value
        }
        visitors {
          value
        }
      }
    }
  }
`

const ANALYSIS_PAGES_DOCUMENT = `
  query McpAnalysisTrendPages($community: String!, $days: Int, $dimension: AnalysisTrendPagesDimension!) {
    analysisTrendPages(community: $community, days: $days, dimension: $dimension) {
      status
      items {
        value
        label
        metrics {
          visitors
          visits
          views
          bounceRate
          visitDuration
        }
      }
      error {
        code
        message
        section
        providerStatus
      }
    }
  }
`

const ANALYSIS_SOURCES_DOCUMENT = `
  query McpAnalysisTrendSources($community: String!, $days: Int, $dimension: AnalysisTrendSourcesDimension!) {
    analysisTrendSources(community: $community, days: $days, dimension: $dimension) {
      status
      items {
        value
        label
        metrics {
          visitors
          visits
          views
        }
      }
      error {
        code
        message
        section
        providerStatus
      }
    }
  }
`

const ANALYSIS_TRAFFIC_DOCUMENT = `
  query McpAnalysisTrendTraffic($community: String!, $days: Int) {
    analysisTrendTraffic(community: $community, days: $days) {
      status
      timezone
      cells {
        weekday
        hour
        visitors
        visits
        views
      }
      error {
        code
        message
        section
        providerStatus
      }
    }
  }
`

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

const analysisPermissions = ['mcp:read', 'analysis.web.read'] as const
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

export const TOOL_MANIFEST: readonly ToolManifestEntry[] = [
  {
    name: 'current_user',
    title: 'Current user',
    description: 'Return the Groupher user bound to this MCP credential.',
    inputSchema: {},
    returnedFields: ['login'],
    permissions: ['mcp:read'],
    resultSchema: z.object({
      sessionState: z.object({
        isValid: z.literal(true),
        user: z.object({ login: z.string().min(1) }),
      }),
    }),
    document: CURRENT_USER_DOCUMENT,
    variables: () => ({}),
    annotations: { readOnlyHint: true },
    mapResult: (data) => {
      const session = data.sessionState as { user?: { login?: string } | null } | null | undefined

      return { login: session?.user?.login ?? null }
    },
  },
  {
    name: 'community_analysis_overview',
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
    permissions: analysisPermissions,
    resultSchema: z.object({ analysisTrendsOverview: overview }),
    document: ANALYSIS_OVERVIEW_DOCUMENT,
    variables: analysisVariables,
    annotations: { readOnlyHint: true },
  },
  {
    name: 'community_analysis_pages',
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
    permissions: analysisPermissions,
    resultSchema: z.object({ analysisTrendPages: breakdown }),
    document: ANALYSIS_PAGES_DOCUMENT,
    variables: analysisDimensionVariables,
    annotations: { readOnlyHint: true },
  },
  {
    name: 'community_analysis_sources',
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
    permissions: analysisPermissions,
    resultSchema: z.object({ analysisTrendSources: breakdown }),
    document: ANALYSIS_SOURCES_DOCUMENT,
    variables: analysisDimensionVariables,
    annotations: { readOnlyHint: true },
  },
  {
    name: 'community_analysis_traffic',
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
    permissions: analysisPermissions,
    resultSchema: z.object({ analysisTrendTraffic: traffic }),
    document: ANALYSIS_TRAFFIC_DOCUMENT,
    variables: analysisVariables,
    annotations: { readOnlyHint: true },
  },
]
