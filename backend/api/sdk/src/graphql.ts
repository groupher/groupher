import { loadDocument } from './documents.ts'
import { ApiSdkError } from './errors.ts'

export type Credential = { token: string }
export type GraphQLTransport = (url: URL, init: RequestInit) => Promise<Response>
export type JsonValue =
  | string
  | number
  | boolean
  | null
  | JsonValue[]
  | { [key: string]: JsonValue }

export type Viewer = {
  isValid: boolean
  user: { login: string } | null
}

export type ArticleWorkingCopy = {
  id: string
  articleId: string
  scopeType: string
  revision: number
}

export type Community = {
  ref: string
  slug: string
  title: string
  desc: string
  locale: string
  author: { login: string } | null
}

export type CommunityLifecycle = {
  ref: string
  slug: string
  lifecycleState: string
}

export type CommunityAdminRequest = {
  id: string
  revision: number
  status: string
}

export type CommunityAdminMembership = {
  memberId: string
  revision: number
  isLord: boolean
  permissions: unknown
  user: { login: string } | null
}

export type CreateCommunityVariables = {
  title: string
  desc: string
  logo: string
  slug: string
  locale?: string
  commandId: string
}

export type RequestCommunityDestroyVariables = {
  community: string
  commandId: string
}

export type InviteCommunityAdminVariables = {
  communityRef: string
  subjectLogin: string
  type: string
  permissions: JsonValue
  commandId: string
}

export type DecideCommunityAdminRequestVariables = {
  requestId: string
  revision: number
  decision: string
  commandId: string
}

export type UpdateCommunityAdminPermissionsVariables = {
  communityRef: string
  memberId: string
  revision: number
  permissions: JsonValue
  commandId: string
}

export type RemoveCommunityAdminVariables = {
  communityRef: string
  memberId: string
  revision: number
  commandId: string
}

export type ImportSource =
  | { platform: 'github'; repo: string; branch: string; contentRoot: string }
  | { platform: 'archive'; sourceKey: string; artifactRef: string }

export type ImportTarget = {
  targetKey: string
  sourceCollectionKeys: string[]
} & (
  | { existingCollectionId: string; newCollectionSpec?: never }
  | {
      existingCollectionId?: never
      newCollectionSpec: { name: string; slug: string; requestKey: string }
    }
)

export type ImportDecision = {
  targetKey: string
} & (
  | {
      contentKey: string
      sourceCollectionKey?: never
      nodeKey?: never
      action:
        | 'keepLocal'
        | 'useSource'
        | 'skip'
        | 'independentCopy'
        | 'share'
        | 'confirmMapping'
        | 'confirmMappingKeepLocal'
        | 'confirmMappingUseSource'
    }
  | {
      contentKey?: never
      sourceCollectionKey: string
      nodeKey: string
      action: 'keepLocal' | 'useSource'
    }
)

export type ImportJob = {
  jobId: string
  status: string
  planRevision: number
  expiresAt: string
  progress: JsonValue
  sourceCollections: JsonValue[]
  targets: JsonValue[]
  plan: JsonValue
  errorCode: string | null
  retryable: boolean
  retryGeneration: string | null
  actions: string[]
}

export type ImportJobVariables = { community: string; jobId: string }
export type StartDocImportVariables = { community: string; source: ImportSource; commandId: string }
export type RetryDocImportVariables = ImportJobVariables & {
  commandId: string
  retryGeneration: string
}
export type SelectDocImportTargetsVariables = ImportJobVariables & {
  planRevision: number
  targets: ImportTarget[]
  decisions: ImportDecision[]
}
export type ConfirmDocImportVariables = ImportJobVariables & {
  planRevision: number
  commandId: string
  decisions: ImportDecision[]
}

export type GraphQLRequestOptions = {
  endpoint: URL
  document: string
  variables: Record<string, unknown>
  credential: Credential
  transport: GraphQLTransport
  timeoutMs: number
}

type GraphQLPayload = {
  data?: Record<string, unknown>
  errors?: Array<{
    message?: unknown
    extensions?: { code?: unknown } & Record<string, unknown>
  }>
}

export function requiredBearer(credential: Credential | undefined): string {
  const token = credential?.token
  if (typeof token !== 'string' || token.length === 0)
    throw new ApiSdkError('A user credential is required.', { code: 'missing_credential' })
  return `Bearer ${token}`
}

/**
 * Runs one repository-owned document against the host-provided endpoint. The Authorization
 * header is built from this call's credential only; the SDK stores no session state.
 */
export async function executeGraphQL<T>(options: GraphQLRequestOptions): Promise<T> {
  const authorization = requiredBearer(options.credential)
  const query = await loadDocument(options.document)
  const response = await options.transport(options.endpoint, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      Authorization: authorization,
    },
    redirect: 'error',
    signal: AbortSignal.timeout(options.timeoutMs),
    body: JSON.stringify({ query, variables: options.variables }),
  })

  let payload: GraphQLPayload
  try {
    payload = (await response.json()) as GraphQLPayload
  } catch (cause) {
    throw new ApiSdkError(`${options.document}: response was not valid JSON.`, {
      code: response.ok ? 'graphql_invalid_response' : 'graphql_http_error',
      status: response.status,
      document: options.document,
      cause,
    })
  }

  const error = payload?.errors?.[0]
  if (error) {
    const message =
      typeof error.message === 'string' ? error.message : JSON.stringify(error.message)
    const code =
      typeof error.extensions?.code === 'string' || typeof error.extensions?.code === 'number'
        ? String(error.extensions.code)
        : response.ok
          ? 'graphql_error'
          : 'graphql_http_error'
    throw new ApiSdkError(
      `${options.document}: ${message}${error.extensions?.code ? ` (${error.extensions.code})` : ''}`,
      {
        code,
        document: options.document,
        details: error.extensions,
        status: response.status,
      },
    )
  }

  if (!response.ok) {
    throw new ApiSdkError(`${options.document}: request failed with HTTP ${response.status}.`, {
      code: 'graphql_http_error',
      document: options.document,
      status: response.status,
    })
  }

  if (!payload?.data || Object.keys(payload.data).length !== 1)
    throw new ApiSdkError('Missing GraphQL operation result.', {
      code: 'graphql_missing_result',
      document: options.document,
    })

  return Object.values(payload.data)[0] as T
}
