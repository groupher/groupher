import type { TypedDocumentNode } from '@graphql-typed-document-node/core'
import {
  AUTH_ERROR,
  hasSignedInHintCookie,
  GROUPHER_AUTH_TOKEN_COOKIE,
} from '@groupher/contracts/auth'
import { LOCAL_PHOENIX_GRAPHQL_ENDPOINT } from '@groupher/contracts/endpoint'
import { GROUPHER_EXPECTED_ACCOUNT_HEADER } from '@groupher/contracts/headers'
import { getRequest, setResponseHeader } from '@tanstack/react-start/server'
import { serializeGraphQLError } from '@workspace/utils/graphql-error'
import { print, type DocumentNode } from 'graphql'

import { readPhoenixTokenCookie } from '~/app/phoenix-token'

export type TGraphQLResponse<TData> = {
  data?: TData
  errors?: Array<{ extensions?: { code?: unknown }; message?: string }>
}

export class GraphQLRequestError extends Error {
  readonly backendCode?: number
  readonly code?: string
  readonly status?: number

  constructor(
    message: string,
    options: { backendCode?: number; code?: string; status?: number } = {},
  ) {
    super(message)
    this.name = 'GraphQLRequestError'
    this.backendCode = options.backendCode
    this.code = options.code
    this.status = options.status
  }
}

/** Returns the request's opaque Phoenix token for the server-to-Phoenix GraphQL hop. */
export const getAuthToken = (): string | null => readPhoenixTokenCookie(getRequest())

// Dashboard HTML and loader data are scoped to the current session.
/** Runs the set private cache header operation at the frontend shared boundary. */
export const setPrivateCacheHeader = (): void => {
  setResponseHeader('cache-control', 'private, no-store')
}

export function fetchGraphQL<TResult, TVariables extends Record<string, unknown>>(
  query: TypedDocumentNode<TResult, TVariables>,
  variables: TVariables,
  token: string | null,
  accountScope?: string | null,
): Promise<TGraphQLResponse<TResult>>
export function fetchGraphQL<TData>(
  query: string | DocumentNode,
  variables: Record<string, unknown>,
  token: string | null,
  accountScope?: string | null,
): Promise<TGraphQLResponse<TData>>
/** Runs the fetch graph ql operation at the frontend shared boundary. */
export async function fetchGraphQL<TData>(
  query: string | DocumentNode,
  variables: Record<string, unknown>,
  token: string | null,
  accountScope?: string | null,
): Promise<TGraphQLResponse<TData>> {
  const endpoint = process.env.GRAPHQL_ENDPOINT || LOCAL_PHOENIX_GRAPHQL_ENDPOINT
  const response = await fetch(endpoint, {
    method: 'POST',
    cache: 'no-store',
    signal: AbortSignal.timeout(10_000),
    headers: {
      'Content-Type': 'application/json',
      ...(token ? { cookie: `${GROUPHER_AUTH_TOKEN_COOKIE}=${token}` } : {}),
      ...(accountScope ? { [GROUPHER_EXPECTED_ACCOUNT_HEADER]: accountScope } : {}),
    },
    body: JSON.stringify({ query: typeof query === 'string' ? query : print(query), variables }),
  })

  if (!response.ok) {
    throw new GraphQLRequestError(`GraphQL request failed with HTTP ${response.status}.`, {
      status: response.status,
    })
  }

  const payload = (await response.json()) as TGraphQLResponse<TData>
  if (payload.errors?.length) {
    const rawCode = payload.errors
      .map((error) => error.extensions?.code)
      .find((value) => value !== undefined)
    const code =
      typeof rawCode === 'string'
        ? rawCode
        : rawCode === 4301 && hasSignedInHint()
          ? AUTH_ERROR.TOKEN_MISSING
          : undefined
    const backendCode = typeof rawCode === 'number' ? rawCode : undefined
    throw new GraphQLRequestError(
      serializeGraphQLError(
        payload.errors.map(({ message }) => message || 'GraphQL request failed.').join('; '),
        code,
      ),
      { backendCode, code, status: response.status },
    )
  }

  return payload
}

/** 从当前服务端请求读取非敏感登录提示。 */
export const hasSignedInHint = (cookieHeader = getRequest().headers.get('cookie')): boolean =>
  hasSignedInHintCookie(cookieHeader)
