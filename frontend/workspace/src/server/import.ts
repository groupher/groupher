import { GROUPHER_USER_AUTHORIZATION_HEADER } from '@groupher/contracts/headers'
import { createServiceAuthClientFromEnv, type TServiceAuthClient } from '@groupher/service/auth'
import { requestBody } from '@groupher/service/http'

type TProxyOptions = {
  archive?: boolean
  backendToken?: string | null
  fetcher?: typeof fetch
  serviceAuthClient?: TServiceAuthClient
}

let serviceAuthClient: TServiceAuthClient | undefined

const serviceUnavailable = (message: string): Response =>
  Response.json(
    { error: { code: 'import_unavailable', message }, ok: false },
    { headers: { 'Cache-Control': 'no-store' }, status: 503 },
  )

const configuredImportUrl = (): URL | Response => {
  const value = process.env.IMPORT_APP_ENDPOINT?.trim()
  if (!value) return serviceUnavailable('Import endpoint is not configured.')

  try {
    return new URL(value)
  } catch {
    return serviceUnavailable('Import endpoint is not configured correctly.')
  }
}

/** Proxies one authenticated Workspace server request to the standalone Import service. */
export const proxyImportRequest = async (
  request: Request,
  {
    archive = false,
    backendToken = null,
    fetcher = fetch,
    serviceAuthClient: injectedClient,
  }: TProxyOptions = {},
): Promise<Response> => {
  const started = performance.now()
  const trace = (stage: string, status?: number) => {
    if (archive)
      console.info('[docs-archive]', {
        stage,
        status,
        elapsedMs: Math.round(performance.now() - started),
      })
  }
  trace('start')
  const baseUrl = configuredImportUrl()
  if (baseUrl instanceof Response) {
    trace('configuration', baseUrl.status)
    return baseUrl
  }

  let token: string
  try {
    const client =
      injectedClient || (serviceAuthClient ??= createServiceAuthClientFromEnv(process.env, fetcher))
    token = await client.getToken({
      resource: process.env.IMPORT_SERVICE_AUTH_RESOURCE || 'https://import.groupher.com/internal',
      scopes: (process.env.IMPORT_SERVICE_AUTH_SCOPES || 'docs:import:proxy')
        .split(/\s+/u)
        .filter(Boolean),
    })
  } catch {
    trace('service-auth-failed', 503)
    return serviceUnavailable('Workspace service authentication is not configured.')
  }

  trace('service-auth')
  const currentUrl = new URL(request.url)
  const targetUrl = new URL(`${currentUrl.pathname}${currentUrl.search}`, baseUrl)
  const headers = archive
    ? new Headers({ 'content-type': 'application/zip', 'cache-control': 'no-store' })
    : new Headers(request.headers)
  headers.delete('cookie')
  headers.delete('host')
  headers.set('authorization', `Bearer ${token}`)
  if (backendToken) {
    headers.set(GROUPHER_USER_AUTHORIZATION_HEADER, `Bearer ${backendToken}`)
  } else {
    headers.delete(GROUPHER_USER_AUTHORIZATION_HEADER)
  }

  const body = archive ? await archiveBody(request) : await requestBody(request)
  if (body instanceof Response) {
    trace('request-rejected', body.status)
    return body
  }

  const init: RequestInit = { body, cache: 'no-store', headers, method: request.method }
  if (!archive) return fetcher(targetUrl, init)

  const target =
    targetUrl.hostname === '127.0.0.1' && targetUrl.port === '8001'
      ? 'local-import'
      : targetUrl.hostname === 'import.groupher.localhost'
        ? 'local-proxy'
        : 'other'
  trace('request-ready-' + target)
  const signal = AbortSignal.any([request.signal, AbortSignal.timeout(ARCHIVE_TIMEOUT_MS)])
  let stage = 'upstream-fetch'
  try {
    const response = await fetcher(targetUrl, { ...init, signal, redirect: 'manual' })
    trace('upstream-headers', response.status)
    if (response.status >= 300 && response.status < 400) {
      trace('upstream-redirect-rejected', response.status)
      return serviceUnavailable('Archive service unavailable.')
    }
    stage = 'upstream-body'
    const payload = await response.json()
    trace('upstream-complete', response.status)
    return Response.json(payload, {
      status: response.status,
      headers: { 'cache-control': 'no-store' },
    })
  } catch (error) {
    trace(stage + (signal.aborted ? '-aborted' : '-failed'), 503)
    trace('failure-' + archiveFailure(error))
    return serviceUnavailable('Archive service unavailable.')
  }
}

const transportCodes = new Set([
  'ECONNREFUSED',
  'ECONNRESET',
  'ENOTFOUND',
  'EAI_AGAIN',
  'ETIMEDOUT',
  'UND_ERR_CONNECT_TIMEOUT',
  'UND_ERR_SOCKET',
  'UND_ERR_HEADERS_TIMEOUT',
  'ERR_INVALID_ARG_TYPE',
  'ERR_INVALID_URL',
  'ERR_INVALID_STATE',
])

function archiveFailure(error: unknown): string {
  if (!(error instanceof Error)) return 'unknown'
  const cause = error.cause instanceof Error ? error.cause : error
  if ('code' in cause && typeof cause.code === 'string' && transportCodes.has(cause.code)) {
    return cause.code
  }
  if (error.name === 'AbortError' || error.name === 'TimeoutError') return error.name
  if (error instanceof SyntaxError) return 'invalid-json'
  if (error instanceof TypeError) {
    if (/duplex|body.*stream|body.*used/i.test(error.message)) return 'body'
    if (/signal|abort/i.test(error.message)) return 'signal'
    if (/header/i.test(error.message)) return 'headers'
    if (/redirect/i.test(error.message)) return 'redirect'
    if (/cache/i.test(error.message)) return 'cache'
    if (/network|fetch failed/i.test(error.message)) return 'network'
    return 'type-error'
  }
  return 'unknown'
}

// Two Phoenix calls may take 15s each. Allow time for service authentication,
// delegation verification, transferring up to 50 MiB and storing the archive.
const ARCHIVE_TIMEOUT_MS = 90_000
const MAX_ARCHIVE_BYTES = 50 * 1024 * 1024

async function archiveBody(request: Request): Promise<ArrayBuffer | Response> {
  const error = (status: number) =>
    Response.json(
      { errorCode: 'import_input_invalid', retryable: false },
      { status, headers: { 'cache-control': 'no-store' } },
    )
  const params = new URL(request.url).searchParams
  const communityRef = params.get('communityRef')
  if (
    request.headers.get('content-type') !== 'application/zip' ||
    !/^cm_[0-9a-f]{32}$/.test(communityRef ?? '') ||
    !params.get('sourceKey')?.trim() ||
    [...params].length !== 2 ||
    !request.body
  )
    return error(400)
  if (Number(request.headers.get('content-length')) > MAX_ARCHIVE_BYTES) return error(413)

  const reader = request.body.getReader()
  const parts: Uint8Array[] = []
  let size = 0
  while (true) {
    const { value, done } = await reader.read()
    if (done) break
    size += value.byteLength
    if (size > MAX_ARCHIVE_BYTES) {
      await reader.cancel()
      return error(413)
    }
    parts.push(value)
  }
  if (!size) return error(400)
  const bytes = new Uint8Array(size)
  let offset = 0
  for (const part of parts) {
    bytes.set(part, offset)
    offset += part.byteLength
  }
  return bytes.buffer
}
