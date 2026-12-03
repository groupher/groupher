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

import { API_TOKEN_ORIGIN_HEADER, buildProxyHeaders } from './headers'

let startedAt: number | undefined

const notFound = (): Response => new Response('Not Found', { status: 404 })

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

const proxyRequest = async (request: Request, target: PublicRoute, env: Env): Promise<Response> => {
  const incomingUrl = new URL(request.url)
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
    target.targetKind === 'landing' ||
    target.targetKind === 'community' ||
    target.targetKind === 'auth'
  ) {
    const binding =
      target.targetKind === 'landing'
        ? env.LANDING
        : target.targetKind === 'community'
          ? env.COMMUNITY
          : env.AUTH
    if (!binding) return notFound()
    incomingUrl.pathname = target.pathname
    return binding.fetch(new Request(incomingUrl, init))
  }

  if (target.targetKind === 'press') {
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
    })

    try {
      const response =
        target.targetKind === 'health'
          ? healthResponse(env)
          : target.targetKind === 'not-found'
            ? notFound()
            : target.targetKind === 'press' && env.PRESS_PUBLIC_DISABLED !== 'false'
              ? pressDisabled()
              : validateGraphQLRequest(request, target) ||
                (await proxyRequest(request, target, env))

      console.log(
        JSON.stringify({
          event: 'edge_router_request',
          hostname: url.hostname,
          method: request.method,
          routeClass: target.routeClass,
          target: target.targetKind,
          status: response.status,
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
          target: target.targetKind,
          durationMs: Date.now() - requestStartedAt,
          error: error instanceof Error ? error.message : 'Unknown error',
        }),
      )
      if (target.targetKind === 'press') return pressDisabled()
      throw error
    }
  },
} satisfies ExportedHandler<Env>
