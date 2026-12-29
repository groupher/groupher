import { describe, expect, it } from 'vitest'

import { validateWidgetRequest } from './widget'

const origin = 'https://customer.example'
const request = () =>
  new Request('https://groupher.com/api/widget/graphql?widgetId=w_AAECAwQFBgcICQoLDA0ODw', {
    method: 'POST',
    headers: { origin, authorization: 'Bearer invalid-for-widget' },
  })

describe('Widget credential rejection', () => {
  it.each([
    ['unreachable upstream', () => Promise.reject(new Error('Connection refused'))],
    ['unavailable upstream', () => Promise.resolve(new Response(null, { status: 503 }))],
    [
      'mismatched origin',
      () =>
        Promise.resolve(
          new Response(null, { status: 204, headers: { 'access-control-allow-origin': '*' } }),
        ),
    ],
  ] as const)('keeps the 400 private for %s', async (_, probe) => {
    const response = await validateWidgetRequest(request(), probe)
    expect(response?.status).toBe(400)
    expect(response?.headers.get('vary')).toBe('Origin')
    expect(response?.headers.get('access-control-allow-origin')).toBeNull()
    expect(await response?.json()).toMatchObject({
      errors: [{ extensions: { code: 'WIDGET_MIXED_CREDENTIALS' } }],
    })
  })

  it('aborts a stalled upstream without disclosing an unconfirmed origin', async () => {
    const response = await validateWidgetRequest(
      request(),
      (_, signal) =>
        new Promise<Response>((_, reject) =>
          signal.addEventListener('abort', () => reject(signal.reason), { once: true }),
        ),
    )
    expect(response?.status).toBe(400)
    expect(response?.headers.get('vary')).toBe('Origin')
    expect(response?.headers.get('access-control-allow-origin')).toBeNull()
  })
})

describe('Widget posting credentials', () => {
  const base = 'https://groupher.com/api/widgets/w_AAECAwQFBgcICQoLDA0ODw/'
  const allowOrigin = async () =>
    new Response(null, { status: 204, headers: { 'access-control-allow-origin': origin } })

  it.each(['session/issue', 'session/rotate', 'session/revoke', 'uploads', 'locator'])(
    'rejects an ambient account cookie on %s before forwarding the body',
    async (path) => {
      const req = new Request(base + path, {
        method: 'POST',
        headers: { cookie: 'groupher-auth.token=account', authorization: 'Bearer posting', origin },
      })
      const rejection = await validateWidgetRequest(req, allowOrigin)
      expect(rejection?.status).toBe(400)
      expect(rejection?.headers.get('access-control-allow-origin')).toBe(origin)
    },
  )

  it('rejects a competing installation ID on an upload', async () => {
    const req = new Request(base + 'uploads?widgetId=w_AAECAwQFBgcICQoLDA0ODw')
    expect((await validateWidgetRequest(req, allowOrigin))?.status).toBe(400)
  })
})
