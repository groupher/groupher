import { isIP } from 'node:net'

import { hasCommunityBearer } from '@groupher/contracts/graphql-auth'

import { API_TOKEN_ORIGIN_HEADER, MCP_REQUEST_ID_HEADER, buildProxyHeaders } from './headers'
import { PHOENIX_ORIGIN, phoenixUrl } from './phoenix'

type RateLimiter = { limit(input: { key: string }): Promise<{ success: boolean }> }

type ApiEnv = {
  API_IP_RATE_LIMITER: RateLimiter
  API_TOKEN_RATE_LIMITER: RateLimiter
  API_TOKEN_ORIGIN_SECRET: string
}

const mcpUpstreamPaths = new Set([
  '/mcp/graphql',
  '/mcp/authorization',
  '/mcp/authorization/issue',
  '/internal/observer/mcp-calls',
  '/internal/observer/mcp-feedbacks',
])

const reject = (status: number, code: string, headers?: Record<string, string>) =>
  Response.json(
    { errors: [{ message: code, extensions: { code } }] },
    { status, headers: { 'cache-control': 'no-store', ...headers } },
  )

const unavailable = (reason: string, requestId: string) => {
  console.error(JSON.stringify({ event: 'api_graphql_unavailable', reason, request_id: requestId }))
  return reject(503, 'API_UNAVAILABLE', { 'x-request-id': requestId })
}

const checkLimit = async (
  limiter: RateLimiter,
  key: string,
  period: number,
  layer: 'ip' | 'token',
  requestId: string,
): Promise<Response | null> => {
  try {
    const { success } = await limiter.limit({ key })
    if (success === true) return null
    if (success === false) {
      console.info(
        JSON.stringify({ event: 'api_graphql_rate_limited', layer, request_id: requestId }),
      )
      return reject(429, 'API_RATE_LIMITED', {
        'retry-after': String(period),
        'x-request-id': requestId,
      })
    }
    return unavailable(`${layer}_binding`, requestId)
  } catch {
    return unavailable(`${layer}_binding`, requestId)
  }
}

const tokenDigest = async (token: string): Promise<string> => {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(token))
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, '0')).join('')
}

const checkCommunityToken = async (request: Request, headers: Headers, env: ApiEnv) => {
  if (request.method !== 'POST') {
    return reject(405, 'API_METHOD_NOT_ALLOWED', { allow: 'POST' })
  }

  const requestId = crypto.randomUUID()
  const ip = request.headers.get('cf-connecting-ip')
  if (!ip || !isIP(ip)) return unavailable('missing_client_ip', requestId)

  const ipRejection = await checkLimit(env.API_IP_RATE_LIMITER, ip, 10, 'ip', requestId)
  if (ipRejection) return ipRejection

  const token = /^[Bb][Ee][Aa][Rr][Ee][Rr] +(grp_[A-Za-z0-9_-]{43})$/.exec(
    headers.get('authorization') ?? '',
  )?.[1]
  if (!token) return reject(401, 'API_TOKEN_INVALID')

  const tokenRejection = await checkLimit(
    env.API_TOKEN_RATE_LIMITER,
    await tokenDigest(token),
    60,
    'token',
    requestId,
  )
  if (tokenRejection) return tokenRejection

  if (!env.API_TOKEN_ORIGIN_SECRET) return unavailable('origin_secret', requestId)
  headers.set(API_TOKEN_ORIGIN_HEADER, env.API_TOKEN_ORIGIN_SECRET)
  headers.delete('cookie')
  return null
}

export default {
  async fetch(request: Request, env: ApiEnv): Promise<Response> {
    const { pathname, search } = new URL(request.url)
    const headers = buildProxyHeaders(request, 'pass-through')
    const mcpRequestId = request.headers.get(MCP_REQUEST_ID_HEADER)

    if (mcpRequestId && mcpUpstreamPaths.has(pathname)) {
      // Phoenix binds this ID only after verifying the MCP caller and the UUID.
      headers.set(MCP_REQUEST_ID_HEADER, mcpRequestId)
    }

    if (pathname === '/graphql' && hasCommunityBearer(headers.get('authorization'))) {
      const rejection = await checkCommunityToken(request, headers, env)
      if (rejection) return rejection
    }

    return fetch(new Request(phoenixUrl(PHOENIX_ORIGIN, pathname, search), request), {
      headers,
      redirect: 'manual',
    })
  },
}
