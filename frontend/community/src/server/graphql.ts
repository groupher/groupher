import type { TypedDocumentNode } from '@graphql-typed-document-node/core'
import { hasSignedInHintCookie, GROUPHER_AUTH_TOKEN_COOKIE } from '@groupher/contracts/auth'
import { getRequest, setResponseHeader } from '@tanstack/react-start/server'
import { print, type DocumentNode } from 'graphql'

export type TGraphQLResponse<TData> = {
  data?: TData
  errors?: Array<{ extensions?: { code?: unknown; mismatch?: unknown }; message?: string }>
}

export class GraphQLRequestError extends Error {
  constructor(
    message: string,
    readonly status: number,
    readonly errors: NonNullable<TGraphQLResponse<unknown>['errors']> = [],
  ) {
    super(message)
    this.name = 'GraphQLRequestError'
  }
}

/** Reads the Groupher auth token from the active TanStack server request. */
export const getAuthToken = (): string | null => {
  const cookieHeader = getRequest().headers.get('cookie')
  if (!cookieHeader) return null
  for (const cookie of cookieHeader.split(';')) {
    const [name, ...value] = cookie.trim().split('=')
    if (name === GROUPHER_AUTH_TOKEN_COOKIE) return value.join('=')
  }
  return null
}

/** Prevents session-scoped loader responses from entering shared caches. */
export const setPrivateCacheHeader = (): void => {
  setResponseHeader('cache-control', 'private, no-store')
}

/** 读取成员凭据时先禁止共享缓存，匿名请求沿用各加载器的缓存策略。 */
export const getPrivateRequestToken = (): string | null => {
  const token = getAuthToken()
  if (token) setPrivateCacheHeader()
  return token
}

type ScenarioSql = {
  requestId: string
  status: string
  sqlCount: number
  elapsedUs: number
  unattributed: number
}
type ScenarioOperation = { name: string; scope: number; status: number; sql?: ScenarioSql }

const scenarioRequests = new WeakMap<
  Request,
  {
    scopes: Map<string, number>
    operations: ScenarioOperation[]
    overflow: boolean
  }
>()

function scenarioRequest() {
  if (process.env.SCENARIO_SSR_TRACE !== '1') return undefined
  const request = getRequest()
  return request.headers.get('x-groupher-scenario-trace') === '1' ? request : undefined
}

function traceScenarioGraphQL(
  request: Request,
  query: string,
  variables: Record<string, unknown>,
  response: Response,
) {
  let trace = scenarioRequests.get(request)
  if (!trace) {
    trace = { scopes: new Map(), operations: [], overflow: false }
    scenarioRequests.set(request, trace)
  }
  if (trace.operations.length >= 64) {
    trace.overflow = true
  } else {
    const key = JSON.stringify([query, variables])
    const scope = trace.scopes.get(key) ?? trace.scopes.size + 1
    trace.scopes.set(key, scope)
    const sql = response.headers.get('x-groupher-scenario-sql')
    trace.operations.push({
      name: query.match(/\b(?:query|mutation)\s+(\w+)/)?.[1] ?? 'anonymous',
      scope,
      status: response.status,
      ...(sql ? { sql: JSON.parse(sql) as ScenarioSql } : {}),
    })
  }
  setResponseHeader(
    'x-groupher-scenario-graphql',
    JSON.stringify({
      operations: trace.operations,
      overflow: trace.overflow,
    }),
  )
}

/** Executes a bounded server-side GraphQL request for Community loaders. */
export async function fetchGraphQL<TData>(
  query: string | DocumentNode | TypedDocumentNode<TData, Record<string, unknown>>,
  variables: Record<string, unknown>,
  token: string | null = null,
  options: { allowErrorCodes?: readonly number[] } = {},
): Promise<TGraphQLResponse<TData>> {
  const scenario = scenarioRequest()
  const document = typeof query === 'string' ? query : print(query)
  const response = await fetch(process.env.GRAPHQL_ENDPOINT || LOCAL_PHOENIX_GRAPHQL_ENDPOINT, {
    method: 'POST',
    cache: 'no-store',
    signal: AbortSignal.timeout(10_000),
    headers: {
      'Content-Type': 'application/json',
      ...(scenario ? { 'x-groupher-scenario-sql': '1' } : {}),
      ...(token ? { cookie: `${GROUPHER_AUTH_TOKEN_COOKIE}=${token}` } : {}),
    },
    body: JSON.stringify({ query: document, variables }),
  })
  if (scenario) traceScenarioGraphQL(scenario, document, variables, response)
  let payload: TGraphQLResponse<TData>
  try {
    payload = (await response.json()) as TGraphQLResponse<TData>
  } catch {
    throw new GraphQLRequestError(
      `GraphQL endpoint returned invalid JSON (${response.status})`,
      response.status,
    )
  }

  if (!response.ok) {
    throw new GraphQLRequestError(
      payload.errors?.[0]?.message || `GraphQL endpoint returned HTTP ${response.status}`,
      response.status,
      payload.errors || [],
    )
  }

  if (payload.errors?.length) {
    const allowedCodes = new Set(options.allowErrorCodes || [])
    const hasOnlyAllowedErrors =
      allowedCodes.size > 0 &&
      payload.errors.every(({ extensions }) => allowedCodes.has(Number(extensions?.code)))
    if (hasOnlyAllowedErrors) return payload

    throw new GraphQLRequestError(
      payload.errors.map((error) => error.message || 'GraphQL request failed').join('; '),
      response.status,
      payload.errors,
    )
  }

  if (payload.data === undefined) {
    throw new GraphQLRequestError('GraphQL response did not include data', response.status)
  }

  return payload
}
import { LOCAL_PHOENIX_GRAPHQL_ENDPOINT } from '@groupher/contracts/endpoint'

/** 从当前服务端请求读取非敏感登录提示。 */
export const hasSignedInHint = (cookieHeader = getRequest().headers.get('cookie')): boolean =>
  hasSignedInHintCookie(cookieHeader)
