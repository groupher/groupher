import { env } from 'cloudflare:test'
import { afterEach, describe, expect, it, vi } from 'vitest'

import worker from '../src/api'

afterEach(() => vi.unstubAllGlobals())

const call = (ip: string, authorization: string) =>
  worker.fetch(
    new Request('https://api.groupher.com/graphql', {
      method: 'POST',
      headers: { 'cf-connecting-ip': ip, authorization },
    }),
    env as Parameters<typeof worker.fetch>[1],
  )

describe('API Worker rate limit bindings in workerd', () => {
  it('limits a single token and a shared egress independently', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(async () => new Response()),
    )

    const sharedToken = 'Bearer grp_' + 'a'.repeat(43)
    for (let i = 0; i < 60; i++) {
      expect((await call('203.0.113.2', sharedToken)).status).toBe(200)
    }
    const byToken = await call('203.0.113.3', sharedToken)
    expect(byToken.status).toBe(429)
    expect(byToken.headers.get('retry-after')).toBe('60')

    for (let i = 0; i < 120; i++) {
      const token = 'Bearer grp_' + String(i).padStart(43, '0')
      expect((await call('203.0.113.4', token)).status).toBe(200)
    }
    const byIp = await call('203.0.113.4', 'Bearer grp_' + 'b'.repeat(43))
    expect(byIp.status).toBe(429)
    expect(byIp.headers.get('retry-after')).toBe('10')
    expect((await call('203.0.113.4', 'Bearer service-token')).status).toBe(200)
  })
})
