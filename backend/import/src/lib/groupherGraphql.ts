/**
 * Implements the Src Lib GroupherGraphql boundary inside Import.
 *
 * Business position:
 *
 *   Workspace proxy / Phoenix import job
 *     -> Import module
 *     -> canonical source tree / apply batch
 *     -> Phoenix persistence boundary
 */

import { GROUPHER_USER_AUTHORIZATION_HEADER } from '@groupher/contracts/headers'
import { createServiceAuthClientFromEnv, type TServiceAuthClient } from '@groupher/service/auth'

import { bounded, type ArchiveTrace } from './import/archiveDiagnostics'

type TGraphQLError = {
  code?: unknown
  extensions?: { code?: unknown; reasonCode?: string }
  message?: unknown
}
type TGraphQLPayload<T> = { data?: T | null; errors?: TGraphQLError[] }

export class GroupherGraphQLError extends Error {
  readonly code?: string

  constructor(
    message: string,
    code?: string,
    readonly status?: number,
    readonly upstreamCode?: string | number,
  ) {
    super(message)
    this.name = 'GroupherGraphQLError'
    this.code = code
  }
}

export type TGroupherGraphQLOptions = {
  backendToken?: string
  trace?: ArchiveTrace
  fetchImpl?: typeof fetch
  graphqlEndpoint?: string
  serviceSubject?: string
  serviceScope?: string
}

/** Resolves delegation subject without leaking import routing details to callers. */
export const resolveDelegationSubject = async (
  backendToken: string,
  trace?: ArchiveTrace,
): Promise<string | null> => {
  const data = await requestGroupherGraphQL<{
    sessionState?: { delegationSubject?: string | null; isValid?: boolean | null } | null
  }>(
    `"Check the cur token is valid or not"
query ResolveDelegationSubject {
      sessionState {
        delegationSubject
        isValid
      }
    }`,
    {},
    {
      backendToken,
      trace,
      serviceSubject: 'service:import',
      serviceScope: 'import:write',
    },
  )

  const subject = data.sessionState?.delegationSubject
  return data.sessionState?.isValid && typeof subject === 'string' && subject.startsWith('user:')
    ? subject
    : null
}

let serviceTokenProvider: TServiceAuthClient | undefined

const configuredGraphQLEndpoint = (): string => {
  const endpoint = process.env.PHOENIX_GRAPHQL_ENDPOINT?.trim()
  if (!endpoint) throw new Error('PHOENIX_GRAPHQL_ENDPOINT is not configured.')
  return endpoint
}

const formatGraphQLErrorMessage = (value: unknown): string | null => {
  if (typeof value === 'string') return value.trim() || null

  if (Array.isArray(value)) {
    const messages = value.map(formatGraphQLErrorMessage).filter(Boolean)
    return messages.length > 0 ? messages.join('; ') : null
  }

  if (typeof value === 'object' && value !== null) {
    const error = value as Record<string, unknown>
    const message = formatGraphQLErrorMessage(error.message)
    const key = typeof error.key === 'string' ? error.key.trim() : ''
    if (message) return key ? `${key}: ${message}` : message

    try {
      return JSON.stringify(value)
    } catch {
      return null
    }
  }

  return value == null ? null : String(value)
}

/** Runs the request groupher graph ql operation at the import boundary. */
export const requestGroupherGraphQL = async <T>(
  query: string,
  variables: Record<string, unknown>,
  options: TGroupherGraphQLOptions,
): Promise<T> =>
  bounded(async (signal) => {
    const headers: Record<string, string> = { 'Content-Type': 'application/json' }
    if (options.serviceSubject) {
      serviceTokenProvider ??= createServiceAuthClientFromEnv()
      const token = await serviceTokenProvider.getToken({
        resource: process.env.SERVICE_AUTH_PHOENIX_RESOURCE || 'https://api.groupher.com/import',
        scopes: [options.serviceScope || 'import:write'],
      })
      headers.Authorization = `Bearer ${token}`
    }
    if (options.backendToken) {
      headers[GROUPHER_USER_AUTHORIZATION_HEADER] = `Bearer ${options.backendToken}`
    }
    const response = await (options.fetchImpl ?? fetch)(
      options.graphqlEndpoint ?? configuredGraphQLEndpoint(),
      {
        body: JSON.stringify({ query, variables }),
        cache: 'no-store',
        headers,
        method: 'POST',
        redirect: 'manual',
        signal,
      },
    )
    options.trace?.record('headers', response.status)
    if (response.status >= 300 && response.status < 400) {
      options.trace?.record('redirect', response.status)
      void response.body?.cancel().catch(() => undefined)
      throw new GroupherGraphQLError('Unexpected upstream redirect.', undefined, response.status)
    }
    const payload = (await response.json().catch(() => null)) as TGraphQLPayload<T> | null
    const errors = payload?.errors ?? []
    const error = errors[0]
    if (!response.ok || error) {
      const upstreamCode = error?.extensions?.code ?? error?.code
      const code =
        error?.extensions?.reasonCode ??
        (typeof upstreamCode === 'string' ? upstreamCode : undefined)
      const message =
        formatGraphQLErrorMessage(error?.message) ??
        `Groupher GraphQL returned HTTP ${response.status}.`
      throw new GroupherGraphQLError(
        message,
        code,
        response.status,
        typeof upstreamCode === 'string' || typeof upstreamCode === 'number'
          ? upstreamCode
          : undefined,
      )
    }
    if (!payload?.data) throw new Error('Groupher GraphQL returned no data.')
    return payload.data
  })
