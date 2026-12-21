import { createRemoteJWKSet, jwtVerify, type JWTVerifyGetKey } from 'jose'

import type { ProducerHealthReport } from './producer-health.ts'

export const producerHealthPath = '/_internal/monitor/producer-health'

/** Independent read channel; no trace write or tool execution is required. */
export function createProducerHealthReader(
  issuer: string,
  jwksUrl: string,
  report: () => ProducerHealthReport | undefined,
  getKey: JWTVerifyGetKey = createRemoteJWKSet(new URL(jwksUrl), { timeoutDuration: 2000 }),
) {
  return async (request: Request) => {
    const headers = { 'Cache-Control': 'no-store', 'Content-Type': 'application/json' }
    if (request.method !== 'GET') return new Response(null, { status: 405, headers })
    try {
      if (request.headers.has('Origin')) throw new Error('Browser request')
      const authorization = request.headers.get('Authorization')
      if (!authorization?.startsWith('Bearer ')) throw new Error('Missing identity')
      const { payload, protectedHeader } = await jwtVerify(authorization.slice(7), getKey, {
        issuer,
        audience: 'mcp:monitor-health',
        algorithms: ['RS256'],
        requiredClaims: ['exp', 'iat', 'jti', 'sub'],
        clockTolerance: 5,
        maxTokenAge: '15m',
      })
      if (
        protectedHeader.typ !== 'service_access+jwt' ||
        payload.sub !== 'service:phoenix' ||
        payload.aud !== 'mcp:monitor-health' ||
        payload.scope !== 'mcp:health:read' ||
        Object.hasOwn(payload, 'mcp_delegation') ||
        typeof payload.exp !== 'number' ||
        typeof payload.iat !== 'number' ||
        payload.exp - payload.iat > 900 ||
        payload.exp <= payload.iat
      )
        throw new Error('Invalid identity')
      const health = report()
      if (!health) return new Response(null, { status: 503, headers })
      return new Response(JSON.stringify(health), { headers })
    } catch {
      return new Response(null, { status: 401, headers })
    }
  }
}
