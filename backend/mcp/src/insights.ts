import { z } from 'zod'

import { McpGraphqlError } from './client.ts'
import {
  feedbackIntent,
  supportsFeedback,
  type FeedbackIntent,
  type McpFeedbackOptions,
} from './feedback.ts'
import { CAPABILITY_REGISTRY, type Capability } from './registry.ts'

type Result = 'success' | 'rejected' | 'failed' | 'unavailable' | 'unknown'
type Stage = 'parameter' | 'authentication' | 'authorization' | 'quota' | 'execution' | 'delivery'
type Field = 'community' | 'days' | 'dimension'
type ErrorCode =
  | 'analysis_unavailable'
  | 'graphql_error'
  | 'invalid_credential'
  | 'invalid_enum'
  | 'invalid_input'
  | 'permission_denied'
  | 'rate_limited'
  | 'response_unavailable'
  | 'upstream_body_unavailable'
  | 'upstream_invalid_response'
  | 'upstream_timeout'
  | 'upstream_unavailable'

export interface McpCallSummary {
  call_id: string
  tool: string
  entry_tool?: 'find_queries' | 'run_query'
  operation?: 'McpCommunityCapabilities' | 'McpAnalysisTrendSources'
  exposure?: 'discoverable'
  occurred_at: string
  duration_ms: number
  transport: 'http'
  result: Result
  request_id?: string
  failure_stage?: Stage
  failure_field?: Field
  error_code?: ErrorCode
  upstream_result?: Exclude<Result, 'unknown'>
  login?: string
  community_slug?: string
  community_id?: string
  client?: string
  client_version?: string
  summary?: {
    days?: number
    dimension?: string
    received?: string
    allowed?: string[]
  }
  mcp_release?: string
  api_release?: string
  feedback_subject?: string
  intent?: FeedbackIntent
}

export interface PhoenixObservation {
  started(): void
  responded(response: Response): void
}

const toolEntries = CAPABILITY_REGISTRY.map(
  (tool) =>
    [
      tool.name,
      {
        tool,
        schema: z.object(tool.inputSchema),
        feedbackSchema: z.object({ ...tool.inputSchema, intent: feedbackIntent.optional() }),
      },
    ] as const,
)
const tools = new Map<string, (typeof toolEntries)[number][1]>(toolEntries)
const dimensions = new Set(
  CAPABILITY_REGISTRY.flatMap((entry) => summaryDimension(entry)?.options ?? []),
)
const isDimension = (value: unknown): value is string =>
  typeof value === 'string' && dimensions.has(value)
const identifier = /^[A-Za-z0-9_.-]+$/

function boundedIdentifier(value: string | null | undefined, limit: number) {
  return value && value.length <= limit && identifier.test(value) ? value : undefined
}

function summaryDimension(tool: Capability) {
  const dimension = tool.inputSchema.dimension
  if (tool.summaryFields?.includes('dimension') && dimension instanceof z.ZodEnum) return dimension
}

function safeArguments(tool: Capability, schema: z.ZodObject, input: unknown) {
  const checked = schema.safeParse(input)
  const values =
    input && typeof input === 'object' && !Array.isArray(input)
      ? (input as Record<string, unknown>)
      : {}
  const summary: NonNullable<McpCallSummary['summary']> = {}
  if (
    tool.summaryFields?.includes('days') &&
    tool.inputSchema.days &&
    typeof values.days === 'number' &&
    z.safeParse(tool.inputSchema.days, values.days).success
  ) {
    summary.days = values.days
  }
  const dimension = summaryDimension(tool)
  if (
    dimension &&
    isDimension(values.dimension) &&
    z.safeParse(dimension, values.dimension).success
  ) {
    summary.dimension = values.dimension
  }

  const issue = checked.error?.issues[0]
  const field = issue?.path[0]
  const failureField =
    field === 'community' || field === 'days' || field === 'dimension' ? field : undefined
  if (failureField === 'dimension' && dimension) {
    summary.allowed = dimension.options.filter(isDimension).sort()
    if (isDimension(values.dimension)) summary.received = values.dimension
  }

  return {
    argumentSummary: Object.keys(summary).length > 0 ? summary : undefined,
    validation: issue
      ? {
          failure_field: failureField,
          error_code:
            issue.code === 'invalid_value' && failureField === 'dimension'
              ? ('invalid_enum' as const)
              : ('invalid_input' as const),
        }
      : undefined,
  }
}

function isAnalysisUnavailable(value: unknown) {
  if (!value || typeof value !== 'object') return false
  return Object.values(value).some(
    (data) => data && typeof data === 'object' && 'status' in data && data.status === 'unavailable',
  )
}

export function observeMcpCall(
  name: string,
  input: unknown,
  release?: string,
  feedbackEnabled = false,
  protocol?: McpCallSummary['entry_tool'],
) {
  const entry = tools.get(name)
  if (!entry && protocol !== 'find_queries') return

  const start = performance.now()
  const { argumentSummary, validation } = entry
    ? safeArguments(
        entry.tool,
        feedbackEnabled && supportsFeedback(name) ? entry.feedbackSchema : entry.schema,
        input === undefined ? {} : input,
      )
    : {}
  const call: McpCallSummary = {
    call_id: crypto.randomUUID(),
    tool: name,
    occurred_at: new Date().toISOString(),
    duration_ms: 0,
    transport: 'http',
    result: 'unknown',
    failure_stage: 'delivery',
    error_code: 'response_unavailable',
    summary: argumentSummary,
    mcp_release: boundedIdentifier(release, 100),
  }
  if (protocol) {
    call.entry_tool = protocol
    call.operation =
      protocol === 'find_queries' ? 'McpCommunityCapabilities' : 'McpAnalysisTrendSources'
    if (protocol === 'run_query') call.exposure = 'discoverable'
  }
  if (validation) {
    Object.assign(call, { result: 'rejected', failure_stage: 'parameter', ...validation })
  }

  let started = false
  let responded = false
  const phoenix: PhoenixObservation = {
    started() {
      started = true
    },
    responded(response) {
      responded = true
      call.request_id = boundedIdentifier(response.headers.get('x-request-id'), 128)
      call.login = boundedIdentifier(response.headers.get('x-groupher-monitor-login'), 64)
      call.community_slug = boundedIdentifier(
        response.headers.get('x-groupher-monitor-community'),
        128,
      )
      const communityId = response.headers.get('x-groupher-monitor-community-id')
      if (call.community_slug && communityId && /^[1-9][0-9]{0,18}$/.test(communityId)) {
        call.community_id = communityId
      }
      call.api_release = boundedIdentifier(response.headers.get('x-groupher-api-release'), 100)
    },
  }

  function complete(
    result: Result,
    stage?: Stage,
    errorCode?: ErrorCode,
    upstreamResult?: McpCallSummary['upstream_result'],
  ) {
    call.result = result
    call.failure_stage = stage
    call.error_code = errorCode
    call.failure_field = undefined
    call.upstream_result = responded ? upstreamResult : undefined
    call.duration_ms = Math.max(0, Math.round(performance.now() - start))
  }

  function deliveryFailed() {
    call.feedback_subject = undefined
    complete('unknown', 'delivery', 'response_unavailable', call.upstream_result)
  }

  return {
    identity: { call_id: call.call_id, occurred_at: call.occurred_at },
    phoenix,
    recordIntent(value: unknown) {
      const checked = feedbackIntent.safeParse(value)
      if (checked.success) call.intent = checked.data
    },
    async issueFeedbackReference(feedback: McpFeedbackOptions) {
      if (call.result !== 'success') return
      const issued = await feedback.issue(call.call_id)
      call.feedback_subject = issued.subject
      return issued.reference
    },
    success(value: unknown) {
      if (isAnalysisUnavailable(value)) {
        complete('unavailable', 'execution', 'analysis_unavailable', 'unavailable')
      } else {
        complete('success', undefined, undefined, 'success')
      }
    },
    deliveryFailed,
    failure(error: unknown) {
      const graphql = error instanceof McpGraphqlError ? error : undefined
      const stage = started ? 'execution' : 'authentication'
      if (graphql?.failure === 'timeout') {
        complete('unknown', stage, 'upstream_timeout')
      } else if (graphql?.failure === 'body') {
        complete('unknown', stage, 'upstream_body_unavailable')
      } else if (graphql?.failure === 'invalid_response') {
        complete('unknown', stage, 'upstream_invalid_response')
      } else if (graphql?.failure === 'transport') {
        complete('unavailable', stage, 'upstream_unavailable')
      } else if (graphql?.status === 429) {
        complete('rejected', 'quota', 'rate_limited', 'rejected')
      } else if (graphql?.status === 401) {
        complete('rejected', 'authentication', 'invalid_credential', 'rejected')
      } else if (graphql?.status === 403 || graphql?.code === '4353') {
        complete('rejected', 'authorization', 'permission_denied', 'rejected')
      } else if (graphql?.failure === 'graphql') {
        complete('failed', 'execution', 'graphql_error', 'failed')
      } else {
        deliveryFailed()
      }
    },
    finish() {
      if (call.duration_ms === 0)
        call.duration_ms = Math.max(0, Math.round(performance.now() - start))
      return call
    },
  }
}

export type McpCallObservation = NonNullable<ReturnType<typeof observeMcpCall>>

export interface McpInsightsOptions {
  release?: string
  feedback?: McpFeedbackOptions
  begin?(id: string, occurredAt: string): void
  collect(calls: readonly McpCallSummary[]): void
}
