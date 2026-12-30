import {
  AUTH_ERROR,
  GROUPHER_AUTH_CSRF_HEADER,
  GROUPHER_AUTH_CSRF_VALUE,
  GROUPHER_AUTH_TOKEN_COOKIE,
  GROUPHER_VIEWER_COOKIE,
} from '@groupher/contracts/auth'
import { hasCommunityBearer, rejectProductCommunityBearer } from '@groupher/contracts/graphql-auth'
import { GROUPHER_EXPECTED_ACCOUNT_HEADER } from '@groupher/contracts/headers'
import { API_ROUTE, isDocAsset, isSubmissionAsset } from '@groupher/route-contract'
import { requestBody } from '@groupher/service/http'

const SCENARIO_SQL_HEADER = 'x-groupher-scenario-sql'

const HOP_BY_HOP_HEADERS = new Set([
  'connection',
  'content-length',
  'keep-alive',
  'proxy-authenticate',
  'proxy-authorization',
  'te',
  'trailer',
  'transfer-encoding',
  'upgrade',
])

const configuredGraphQLEndpoint = (): URL | Response => {
  const value = process.env.GRAPHQL_ENDPOINT?.trim()
  if (!value) {
    return Response.json(
      { errors: [{ message: 'GRAPHQL_ENDPOINT is not configured.' }] },
      { status: 500 },
    )
  }

  try {
    const endpoint = new URL(value)
    if (endpoint.pathname !== '/graphql') {
      throw new Error('Expected /graphql')
    }
    return endpoint
  } catch {
    return Response.json(
      { errors: [{ message: 'GRAPHQL_ENDPOINT is not configured correctly.' }] },
      { status: 500 },
    )
  }
}

const readCookie = (headers: Headers, name: string): string | null => {
  const cookieHeader = headers.get('cookie')
  if (!cookieHeader) return null

  for (const cookie of cookieHeader.split(';')) {
    const [rawName, ...rawValue] = cookie.trim().split('=')
    if (rawName === name) return rawValue.join('=')
  }

  return null
}

const proxyHeaders = (request: Request): Headers => {
  // Do not relay arbitrary platform/client forwarding metadata to Phoenix.
  // Forward only the request headers needed by the GraphQL contract.
  const headers = new Headers()
  const authToken = readCookie(request.headers, GROUPHER_AUTH_TOKEN_COOKIE)
  const viewerSession = readCookie(request.headers, GROUPHER_VIEWER_COOKIE)

  for (const name of [
    'accept',
    'content-type',
    'origin',
    'user-agent',
    GROUPHER_AUTH_CSRF_HEADER,
  ]) {
    const value = request.headers.get(name)
    if (value) headers.set(name, value)
  }

  const expectedAccount = request.headers.get(GROUPHER_EXPECTED_ACCOUNT_HEADER)
  if (expectedAccount !== null) headers.set(GROUPHER_EXPECTED_ACCOUNT_HEADER, expectedAccount)

  const selectedCookies = [
    authToken && `${GROUPHER_AUTH_TOKEN_COOKIE}=${authToken}`,
    viewerSession && `${GROUPHER_VIEWER_COOKIE}=${viewerSession}`,
  ].filter(Boolean)

  if (selectedCookies.length > 0) headers.set('cookie', selectedCookies.join('; '))

  return headers
}

const responseHeaders = (headers: Headers): Headers => {
  const nextHeaders = new Headers()
  const getSetCookie = (headers as Headers & { getSetCookie?: () => string[] }).getSetCookie
  const setCookies = typeof getSetCookie === 'function' ? getSetCookie.call(headers) : undefined

  for (const [name, value] of headers) {
    if (name !== 'set-cookie') nextHeaders.append(name, value)
  }

  for (const cookie of setCookies || []) nextHeaders.append('set-cookie', cookie)
  if (!setCookies?.length) {
    const cookie = headers.get('set-cookie')
    if (cookie) nextHeaders.set('set-cookie', cookie)
  }

  for (const header of HOP_BY_HOP_HEADERS) nextHeaders.delete(header)
  // Fetch transparently decodes an upstream compressed response before its body
  // reaches this route handler. Forwarding the original encoding would make the
  // browser attempt a second decode and fail the GraphQL request.
  nextHeaders.delete('content-encoding')
  return nextHeaders
}

/**
 * Proxies same-origin browser GraphQL requests to Phoenix.
 *
 * TanStack server routes delegate to this helper from `/graphql`. It strips
 * browser credentials before
 * forwarding, then only forwards the canonical auth and anonymous ViewTracker
 * session cookies Phoenix reads.
 *
 * @example
 * ```ts
 * import { proxyGraphQLRequest } from '~/graphql/proxy'
 *
 * export const GET = (request: Request) => proxyGraphQLRequest(request)
 * export const POST = (request: Request) => proxyGraphQLRequest(request)
 * ```
 */
export const proxyGraphQLRequest = async (
  request: Request,
  fetcher: typeof fetch = fetch,
): Promise<Response> => {
  if (hasCommunityBearer(request.headers.get('authorization'))) {
    return rejectProductCommunityBearer()
  }

  if (request.method === 'POST') {
    const contentType = request.headers.get('content-type') || ''
    if (!contentType.startsWith('application/json')) {
      return Response.json(
        {
          errors: [
            { extensions: { code: AUTH_ERROR.INVALID_REQUEST }, message: 'JSON is required.' },
          ],
        },
        { status: 400 },
      )
    }
    if (request.headers.get(GROUPHER_AUTH_CSRF_HEADER) !== GROUPHER_AUTH_CSRF_VALUE) {
      return Response.json(
        {
          errors: [
            { extensions: { code: AUTH_ERROR.INVALID_CSRF }, message: 'CSRF proof is required.' },
          ],
        },
        { status: 400 },
      )
    }
  }

  const endpoint = configuredGraphQLEndpoint()
  if (endpoint instanceof Response) return endpoint

  const requestUrl = new URL(request.url)
  const targetUrl = new URL(endpoint)
  targetUrl.search = requestUrl.search

  const measureSql =
    request.method === 'POST' &&
    process.env.SCENARIO_SSR_TRACE === '1' &&
    process.env.CI === 'true' &&
    process.env.GITHUB_ACTIONS === 'true' &&
    process.env.GROUPHER_E2E_SEED === '1' &&
    endpoint.hostname === '127.0.0.1' &&
    request.headers.get('x-groupher-scenario-trace') === '1'
  const outgoing = proxyHeaders(request)
  if (measureSql) outgoing.set(SCENARIO_SQL_HEADER, '1')
  const response = await fetcher(targetUrl, {
    body: await requestBody(request),
    cache: 'no-store',
    headers: outgoing,
    method: request.method,
  })

  const received = responseHeaders(response.headers)
  if (!measureSql) received.delete(SCENARIO_SQL_HEADER)
  return new Response(response.body, {
    headers: received,
    status: response.status,
    statusText: response.statusText,
  })
}

/** Serves reader-checked images and attachments through the Community origin. */
export async function proxySubmissionAsset(
  request: Request,
  fetcher: typeof fetch = fetch,
): Promise<Response> {
  const { pathname } = new URL(request.url)
  const headers = new Headers({
    'cache-control': 'private, no-store',
    'x-content-type-options': 'nosniff',
  })
  if (request.method !== 'GET' || !isSubmissionAsset(pathname))
    return new Response(null, { status: 404, headers })
  const endpoint = configuredGraphQLEndpoint()
  if (endpoint instanceof Response) return endpoint
  endpoint.pathname = pathname
  const upstream = await fetcher(endpoint, {
    headers: proxyHeaders(request),
    cache: 'no-store',
    redirect: 'manual',
    signal: request.signal,
  })
  if (upstream.status !== 200) return new Response(null, { status: 404, headers })
  for (const name of ['content-type', 'content-disposition']) {
    const value = upstream.headers.get(name)
    if (value) headers.set(name, value)
  }
  return new Response(upstream.body, { headers })
}

/** 原图授权由 Phoenix 按当前读者、集合、文章和版本逐次复核。 */
export async function proxyDocAsset(
  request: Request,
  fetcher: typeof fetch = fetch,
): Promise<Response> {
  const { pathname, search, searchParams } = new URL(request.url)
  const headers = new Headers({
    'cache-control': 'private, no-store',
    'x-content-type-options': 'nosniff',
    'cross-origin-resource-policy': 'same-origin',
  })
  const denied = () => new Response(null, { status: 404, headers })
  if (request.method !== 'GET' || !isDocAsset(pathname) || request.headers.has('authorization')) {
    return denied()
  }

  const required = ['community', 'collectionId', 'articleId']
  const versions = ['workingCopyId', 'snapshotId', 'versionId'].filter((key) =>
    searchParams.has(key),
  )
  const keys = [...required, ...versions]
  if (
    versions.length > 1 ||
    keys.length !== searchParams.size ||
    keys.some((key) => !searchParams.get(key))
  )
    return denied()

  const endpoint = configuredGraphQLEndpoint()
  if (endpoint instanceof Response) return denied()
  endpoint.pathname = pathname
  endpoint.search = search
  endpoint.hash = ''

  try {
    const upstream = await fetcher(endpoint, {
      headers: proxyHeaders(request),
      cache: 'no-store',
      redirect: 'manual',
      signal: request.signal,
    })
    if (upstream.status !== 200 || upstream.headers.get('content-type') !== 'image/png') {
      return denied()
    }
    headers.set('content-type', 'image/png')
    return new Response(upstream.body, { headers })
  } catch {
    return denied()
  }
}

/** Only the two Docs export operations can forward a browser session to Phoenix. */
export async function proxyDocExport(
  request: Request,
  fetcher: typeof fetch = fetch,
): Promise<Response> {
  const { pathname, search } = new URL(request.url)
  const headers = new Headers({
    'cache-control': 'private, no-store',
    'x-content-type-options': 'nosniff',
  })
  const reject = (status: number, errorCode: string) =>
    Response.json({ errorCode, retryable: false }, { status, headers })
  const download = pathname === API_ROUTE.DOCS_EXPORT_DOWNLOAD
  if (
    request.method !== 'POST' ||
    search ||
    (!download && pathname !== API_ROUTE.DOCS_EXPORT_PREPARE) ||
    request.headers.get('content-type')?.split(';')[0] !== 'application/json' ||
    request.headers.get(GROUPHER_AUTH_CSRF_HEADER) !== GROUPHER_AUTH_CSRF_VALUE
  )
    return reject(400, 'import_input_invalid')

  const token = readCookie(request.headers, GROUPHER_AUTH_TOKEN_COOKIE)
  if (!token || hasCommunityBearer(request.headers.get('authorization'))) {
    return reject(403, 'export_forbidden')
  }
  const endpoint = configuredGraphQLEndpoint()
  if (endpoint instanceof Response) return reject(503, 'export_unavailable')
  endpoint.pathname = pathname
  endpoint.search = ''
  endpoint.hash = ''

  try {
    const upstream = await fetcher(endpoint, {
      method: 'POST',
      body: await requestBody(request),
      headers: {
        'content-type': 'application/json',
        [GROUPHER_AUTH_CSRF_HEADER]: GROUPHER_AUTH_CSRF_VALUE,
        cookie: `${GROUPHER_AUTH_TOKEN_COOKIE}=${token}`,
      },
      cache: 'no-store',
      redirect: 'manual',
      signal: request.signal,
    })
    if (upstream.status >= 300 && upstream.status < 400) {
      return reject(503, 'export_unavailable')
    }
    const type = upstream.headers.get('content-type')?.split(';')[0]
    if (!upstream.ok) {
      if (type !== 'application/json') return reject(503, 'export_unavailable')
      const body = await upstream.json()
      const code = body?.errorCode
      if (
        typeof code !== 'string' ||
        ![
          'import_input_invalid',
          'export_forbidden',
          'export_stale',
          'export_blocked',
          'export_expired',
          'export_unavailable',
        ].includes(code)
      )
        return reject(503, 'export_unavailable')
      return reject(upstream.status, code)
    }
    if (upstream.status !== 200 || type !== (download ? 'application/zip' : 'application/json')) {
      return reject(503, 'export_unavailable')
    }
    headers.set('content-type', type)
    if (download) {
      const disposition = upstream.headers.get('content-disposition') ?? ''
      if (!/^attachment; filename="docs-(native|markdown)\.zip"$/.test(disposition)) {
        return reject(503, 'export_unavailable')
      }
      headers.set('content-disposition', disposition)
    }
    return new Response(upstream.body, { status: 200, headers })
  } catch {
    return reject(503, 'export_unavailable')
  }
}
