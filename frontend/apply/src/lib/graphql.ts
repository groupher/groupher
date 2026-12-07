import type { TypedDocumentNode } from '@graphql-typed-document-node/core'
import { GROUPHER_AUTH_CSRF_HEADER, GROUPHER_AUTH_CSRF_VALUE } from '@groupher/contracts/auth'
import { print } from 'graphql'

type GraphQLResponse<T> = {
  data?: T
  errors?: Array<{ extensions?: { code?: unknown; reasonCode?: unknown }; message?: string }>
}

export class ClientGraphQLError extends Error {
  reasonCode?: string

  constructor(message: string, reasonCode?: string) {
    super(message)
    this.name = 'ClientGraphQLError'
    this.reasonCode = reasonCode
  }
}

/** Runs the client graph ql operation at the frontend shared boundary. */
export const clientGraphQL = async <TData, TVariables extends object>(
  query: TypedDocumentNode<TData, TVariables>,
  variables: TVariables,
): Promise<TData> => {
  const response = await fetch('/apply/graphql', {
    method: 'POST',
    credentials: 'include',
    headers: {
      'content-type': 'application/json',
      [GROUPHER_AUTH_CSRF_HEADER]: GROUPHER_AUTH_CSRF_VALUE,
    },
    body: JSON.stringify({ query: print(query), variables }),
  })
  const responseText = await response.text()
  let payload: GraphQLResponse<TData>
  try {
    payload = JSON.parse(responseText) as GraphQLResponse<TData>
  } catch {
    throw new ClientGraphQLError(`Request failed with HTTP ${response.status}.`)
  }
  if (!response.ok || payload.errors?.length) {
    const error = payload.errors?.[0]
    const rawCode = error?.extensions?.reasonCode ?? error?.extensions?.code
    throw new ClientGraphQLError(
      error?.message || `Request failed with HTTP ${response.status}.`,
      typeof rawCode === 'string' ? rawCode : undefined,
    )
  }
  if (!payload.data) throw new ClientGraphQLError('Response did not include data.')
  return payload.data
}
