import {
  AUTH_ERROR,
  GROUPHER_AUTH_CSRF_HEADER,
  GROUPHER_AUTH_CSRF_VALUE,
} from '@groupher/contracts/auth'
import { SERVICE_HEALTH_SCHEMA_VERSION } from '@groupher/contracts/health'
import {
  PRODUCTION_PLATFORM_HOSTS,
  resolvePublicRoute,
  validateWidgetRequest,
  type PublicRoute,
} from '@groupher/route-contract'

import { iconResourcePath } from '../../../frontend/icons/distribution/paths'
import { proxyIconResource } from '../../../frontend/icons/distribution/proxy'

import { API_TOKEN_ORIGIN_HEADER, buildProxyHeaders } from './headers'

let startedAt: number | undefined

const notFound = (): Response => new Response('Not Found', { status: 404 })

const mcpUnavailable = (status: number): Response => new Response('MCP unavailable', { status })

const mcpResponse = (upstream: Response, requestId: string): Response => {
  const response = new Response(upstream.body, upstream)
  response.headers.set('cache-control', 'no-store')
  response.headers.set('x-request-id', requestId)
  return response
}

const checkMcpAccess = (request: Request, env: Env): Response | null => {
  if (env.MCP_ACCESS === 'public') return null
  if (env.MCP_ACCESS !== 'restricted') return mcpUnavailable(503)

  // Cloudflare supplies this header on the public Worker Route.
  const ip = request.headers.get('cf-connecting-ip')
  return ip && env.MCP_ALLOWED_IPS?.split(',').includes(ip) ? null : mcpUnavailable(403)
}

const pressDisabled = (): Response =>
  new Response('Press public output is temporarily disabled.\n', {
    headers: {
      'cache-control': 'no-store',
      'content-type': 'text/plain; charset=utf-8',
      'retry-after': '60',
    },
    status: 503,
  })

const invalidGraphQLRequest = (message: string): Response =>
  Response.json(
    { errors: [{ extensions: { code: AUTH_ERROR.INVALID_CSRF }, message }] },
    { status: 400 },
  )

const validateGraphQLRequest = (request: Request, target: PublicRoute): Response | null => {
  if (target.requestHeaderPolicy !== 'graphql-browser-clean' || request.method !== 'POST') {
    return null
  }
  if (!request.headers.get('content-type')?.startsWith('application/json')) {
    return invalidGraphQLRequest('JSON is required.')
  }
  if (request.headers.get(GROUPHER_AUTH_CSRF_HEADER) !== GROUPHER_AUTH_CSRF_VALUE) {
    return invalidGraphQLRequest('CSRF proof is required.')
  }
  return null
}

const readCustomDomains = (value: string): Record<string, string> => {
  try {
    const parsed: unknown = JSON.parse(value)
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed)
      ? (parsed as Record<string, string>)
      : {}
  } catch {
    return {}
  }
}

const platformHosts = (env: Env): readonly string[] =>
  (env.NODE_ENV as string) === 'development'
    ? [...PRODUCTION_PLATFORM_HOSTS, 'groupher.localhost', 'localhost', '127.0.0.1']
    : PRODUCTION_PLATFORM_HOSTS

const targetUrl = (base: string, pathname: string, search: string): URL => {
  const url = new URL(base)
  url.pathname = pathname
  url.search = search
  return url
}

const checkApiTokenLimit = async (headers: Headers, env: Env): Promise<Response | null> => {
  const token = /^Bearer +(grp_[A-Za-z0-9_-]{43})$/i.exec(headers.get('authorization') ?? '')?.[1]
  if (!token || !token.startsWith('grp_')) {
    return Response.json({ errors: [{ message: 'Invalid API token' }] }, { status: 401 })
  }

  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(token))
  const key = Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, '0')).join(
    '',
  )
  const { success } = await env.API_TOKEN_RATE_LIMITER.limit({ key })
  if (!success) {
    return Response.json(
      { errors: [{ message: 'Rate limit exceeded' }] },
      {
        status: 429,
        headers: { 'cache-control': 'no-store', 'retry-after': '60' },
      },
    )
  }
  if (env.NODE_ENV === 'production' && !env.API_TOKEN_ORIGIN_SECRET) {
    return Response.json({ errors: [{ message: 'API unavailable' }] }, { status: 503 })
  }
  if (env.API_TOKEN_ORIGIN_SECRET) headers.set(API_TOKEN_ORIGIN_HEADER, env.API_TOKEN_ORIGIN_SECRET)
  return null
}

const proxyRequest = async (
  request: Request,
  target: PublicRoute,
  env: Env,
  requestId?: string,
): Promise<Response> => {
  const incomingUrl = new URL(request.url)
  if (
    env.NODE_ENV === 'production' &&
    target.targetType === 'landing' &&
    iconResourcePath(incomingUrl.pathname)
  ) {
    const iconResponse = await proxyIconResource(request)
    if (iconResponse) return iconResponse
  }
  const headers = buildProxyHeaders(request, target.requestHeaderPolicy, target.communitySlug)
  if (target.requestHeaderPolicy === 'graphql-token') {
    const rejection = await checkApiTokenLimit(headers, env)
    if (rejection) return rejection
  }
  if (target.requestHeaderPolicy === 'widget-public') {
    if (env.API_TOKEN_ORIGIN_SECRET)
      headers.set(API_TOKEN_ORIGIN_HEADER, env.API_TOKEN_ORIGIN_SECRET)
    const rejection = await validateWidgetRequest(request, (preflight, signal) => {
      if (env.API_TOKEN_ORIGIN_SECRET)
        preflight.set(API_TOKEN_ORIGIN_HEADER, env.API_TOKEN_ORIGIN_SECRET)
      const ip = request.headers.get('cf-connecting-ip')
      if (ip) preflight.set('x-forwarded-for', ip)
      return fetch(targetUrl(env.API_SITE, target.pathname, incomingUrl.search), {
        method: 'OPTIONS',
        headers: preflight,
        signal,
        redirect: 'manual',
      })
    })
    if (rejection) return rejection
  }
  const init: RequestInit = {
    method: request.method,
    headers,
    redirect: 'manual',
  }
  if (!['GET', 'HEAD'].includes(request.method.toUpperCase())) {
    init.body = request.body
    ;(init as RequestInit & { duplex: 'half' }).duplex = 'half'
  }

  if (
    target.targetType === 'landing' ||
    target.targetType === 'community' ||
    target.targetType === 'auth'
  ) {
    const binding =
      target.targetType === 'landing'
        ? env.LANDING
        : target.targetType === 'community'
          ? env.COMMUNITY
          : env.AUTH
    if (!binding) return notFound()
    incomingUrl.pathname = target.pathname
    return binding.fetch(new Request(incomingUrl, init))
  }

  if (target.targetType === 'mcp') {
    if (!env.MCP) return mcpUnavailable(503)
    if (requestId) headers.set('x-request-id', requestId)
    return env.MCP.fetch(new Request(incomingUrl, init))
  }

  if (target.targetType === 'press') {
    incomingUrl.pathname = target.pathname
    return env.PRESS.fetch(new Request(incomingUrl, init))
  }

  return fetch(new Request(targetUrl(env.API_SITE, target.pathname, incomingUrl.search), init))
}

const healthResponse = (env: Env): Response => {
  const now = Date.now()
  startedAt ??= now

  return Response.json({
    schemaVersion: SERVICE_HEALTH_SCHEMA_VERSION,
    status: 'ok',
    service: 'edge-router',
    version: env.CF_VERSION_METADATA.id,
    environment: env.NODE_ENV,
    timestamp: new Date().toISOString(),
    uptimeMs: now - startedAt,
    checks: [],
  })
}

export default {
  async fetch(request, env): Promise<Response> {
    const requestStartedAt = Date.now()
    const url = new URL(request.url)
    const target = resolvePublicRoute({
      hostname: url.hostname,
      pathname: url.pathname,
      search: url.search,
      method: request.method,
      customDomainCommunities: readCustomDomains(env.CUSTOM_DOMAIN_COMMUNITIES),
      platformHosts: platformHosts(env),
      mcpHost: env.MCP_RESOURCE ? new URL(env.MCP_RESOURCE).hostname : undefined,
    })

    const requestId = target.requestHeaderPolicy === 'mcp' ? crypto.randomUUID() : undefined
    try {
      const upstream =
        target.targetType === 'health'
          ? healthResponse(env)
          : target.targetType === 'not-found'
            ? target.allowedMethods
              ? new Response('Method Not Allowed', {
                  status: 405,
                  headers: { allow: target.allowedMethods.join(', ') },
                })
              : notFound()
            : target.targetType === 'press' && env.PRESS_PUBLIC_DISABLED !== 'false'
              ? pressDisabled()
              : (target.targetType === 'mcp' && checkMcpAccess(request, env)) ||
                validateGraphQLRequest(request, target) ||
                (await proxyRequest(request, target, env, requestId))

      const response = requestId ? mcpResponse(upstream, requestId) : upstream
      console.log(
        JSON.stringify({
          event: 'edge_router_request',
          hostname: url.hostname,
          method: request.method,
          routeClass: target.routeClass,
          target: target.targetType,
          status: response.status,
          requestId,
          durationMs: Date.now() - requestStartedAt,
        }),
      )
      return response
    } catch (error) {
      console.error(
        JSON.stringify({
          event: 'edge_router_request_error',
          hostname: url.hostname,
          method: request.method,
          routeClass: target.routeClass,
          target: target.targetType,
          durationMs: Date.now() - requestStartedAt,
          requestId,
          error:
            target.targetType === 'mcp'
              ? undefined
              : error instanceof Error
                ? error.message
                : 'Unknown error',
        }),
      )
      if (target.targetType === 'press') return pressDisabled()
      if (requestId) return mcpResponse(mcpUnavailable(502), requestId)
      throw error
    }
  },
} satisfies ExportedHandler<Env>
