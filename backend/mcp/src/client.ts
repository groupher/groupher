import type { PhoenixObservation } from './insights.ts'

export interface GraphqlClient {
  query<T>(
    document: string,
    variables?: Record<string, unknown>,
    observation?: PhoenixObservation,
    command?: boolean,
  ): Promise<T>
}

export class McpGraphqlError extends Error {
  constructor(
    message: string,
    readonly status?: number,
    readonly code?: string,
    readonly failure?: 'timeout' | 'transport' | 'body' | 'invalid_response' | 'graphql',
  ) {
    super(message)
    this.name = 'McpGraphqlError'
  }
}

export const MCP_REQUEST_ID_HEADER = 'x-groupher-mcp-request-id'

export function mcpRequestId(request: Request): string {
  const id = request.headers.get('x-request-id')
  return id && /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(id) ? id : crypto.randomUUID()
}

// Leave time for both Auth and Phoenix within the 20-second delegation window.
export async function upstream(
  url: URL | string,
  init: RequestInit,
  fetchImpl = fetch,
  limitSource: 'MCP' | 'Auth delegation' = 'MCP',
  observation?: PhoenixObservation,
) {
  observation?.started()
  const signal = init.signal ?? AbortSignal.timeout(8000)
  const response = await fetchImpl(url, {
    ...init,
    redirect: 'manual',
    signal,
  }).catch((error: unknown) => {
    throw unavailable(timedOut(error, signal) ? 'timeout' : 'transport')
  })
  observation?.responded(response)
  if (response.status === 429) {
    const delay = response.headers.get('Retry-After')
    const retry = delay && /^\d+$/.test(delay) ? ` Retry after ${delay}s.` : ''
    throw new McpGraphqlError(`${limitSource} rate limit reached.${retry}`, 429)
  }
  if (response.status === 408 || response.status === 504) throw unavailable('timeout')
  if (response.status >= 500 || response.status === 0) throw unavailable()
  return response
}

export function unavailable(failure: McpGraphqlError['failure'] = 'transport') {
  return new McpGraphqlError('MCP temporarily unavailable. Please retry.', 503, undefined, failure)
}

interface ClientOptions {
  endpoint: string
  token: string
  requestId?: string
  fetchImpl?: typeof fetch
}

function timedOut(error: unknown, signal: AbortSignal) {
  return [error, signal.reason].some(
    (reason) => reason instanceof Error && reason.name === 'TimeoutError',
  )
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
}

function graphqlError(error: unknown) {
  if (!isRecord(error)) return

  const message = typeof error.message === 'string' && error.message ? error.message : undefined
  const value = isRecord(error.extensions) ? error.extensions.code : undefined
  const code = typeof value === 'number' || typeof value === 'string' ? String(value) : undefined
  if (message || code) return { message, code }
}

export function createGraphqlClient({
  endpoint,
  token,
  requestId,
  fetchImpl = fetch,
}: ClientOptions): GraphqlClient {
  return {
    async query<T>(
      document: string,
      variables: Record<string, unknown> = {},
      observation?: PhoenixObservation,
      command = false,
    ) {
      const signal = AbortSignal.timeout(8000)
      const response = await upstream(
        endpoint,
        {
          method: 'POST',
          headers: {
            authorization: `Bearer ${token}`,
            'content-type': 'application/json',
            ...(requestId && { [MCP_REQUEST_ID_HEADER]: requestId }),
          },
          body: JSON.stringify({ query: document, variables }),
          signal,
        },
        fetchImpl,
        'MCP',
        observation,
      )

      const rejection = response.status === 401 || response.status === 403
      const httpError = () =>
        new McpGraphqlError(`MCP endpoint returned HTTP ${response.status}`, response.status)
      let body: string
      try {
        body = await response.text()
      } catch (error) {
        throw rejection ? httpError() : unavailable(timedOut(error, signal) ? 'timeout' : 'body')
      }

      let payload: unknown
      try {
        payload = JSON.parse(body)
      } catch {
        throw rejection ? httpError() : unavailable('invalid_response')
      }

      const errors = isRecord(payload) && Array.isArray(payload.errors) ? payload.errors : []
      const firstError = graphqlError(errors[0])
      if (command && response.ok && isRecord(payload)) {
        const state = isRecord(payload.extensions) ? payload.extensions.command : undefined
        if (state === 'committed') {
          return {command: state, data: payload.data, ...(errors.length ? {errors: errors.map(graphqlError)} : {})} as T
        }
        if (state === 'failed' || state === 'rejected') {
          throw new McpGraphqlError(firstError?.message ?? 'Command rejected', response.status, state === 'failed' ? 'COMMAND_FAILED' : 'COMMAND_REJECTED', 'graphql')
        }
        throw new McpGraphqlError('Command result unknown. Reuse the same commandId and arguments.', response.status, 'COMMAND_UNKNOWN')
      }
      if (firstError) {
        throw new McpGraphqlError(
          firstError.message || 'MCP operation failed.',
          response.status,
          firstError.code,
          'graphql',
        )
      }
      if (rejection) throw httpError()

      if (
        !response.ok ||
        !isRecord(payload) ||
        'errors' in payload ||
        !isRecord(payload.data) ||
        Object.keys(payload.data).length === 0
      ) {
        throw unavailable('invalid_response')
      }

      return payload.data as T
    },
  }
}
