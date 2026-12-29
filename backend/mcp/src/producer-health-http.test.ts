import { generateKeyPair, SignJWT } from 'jose'
import { describe, expect, it } from 'vitest'

import { createProducerHealthReader } from './producer-health-http.ts'
import { createProducerHealth } from './producer-health.ts'

describe('independent producer health reader', () => {
  it('authenticates service-only reads even when trace delivery failed', async () => {
    const keys = await generateKeyPair('RS256')
    const issuer = 'https://auth.example'
    const health = createProducerHealth()
    const at = new Date().toISOString()
    health.begin('failed', at)
    health.settle('failed', false)
    const reader = createProducerHealthReader(
      issuer,
      'https://auth.example/jwks',
      health.snapshot,
      async () => keys.publicKey,
    )
    const token = (claims: Record<string, unknown> = {}, audience = 'mcp:monitor-health') =>
      new SignJWT({ scope: 'mcp:health:read', ...claims })
        .setProtectedHeader({ alg: 'RS256', typ: 'service_access+jwt' })
        .setIssuer(issuer)
        .setSubject('service:phoenix')
        .setAudience(audience)
        .setJti(crypto.randomUUID())
        .setIssuedAt()
        .setExpirationTime('5m')
        .sign(keys.privateKey)
    const request = (jwt?: string, origin?: string) =>
      new Request('https://mcp.example/_internal/monitor/producer-health', {
        headers: {
          ...(jwt && { Authorization: `Bearer ${jwt}` }),
          ...(origin && { Origin: origin }),
        },
      })
    const result = await reader(request(await token()))
    expect(result.status).toBe(200)
    expect(result.headers.get('cache-control')).toBe('no-store')
    expect(await result.json()).toMatchObject({
      state: 'failed',
      failed_count: 1,
      confirmed_until: at,
    })
    for (const invalid of [
      undefined,
      await token({}, 'phoenix:mcp-monitor'),
      await token({ scope: 'mcp:observe' }),
      await token({ mcp_delegation: {} }),
    ]) {
      expect((await reader(request(invalid))).status).toBe(401)
    }
    expect((await reader(request(await token(), 'https://browser.example'))).status).toBe(401)
    expect(
      (
        await reader(
          new Request('https://mcp.example/_internal/monitor/producer-health', { method: 'POST' }),
        )
      ).status,
    ).toBe(405)
  })
})
