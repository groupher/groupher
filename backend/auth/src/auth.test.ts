import { createHash } from 'node:crypto'

import GitHub from '@auth/core/providers/github'
import { AUTH_ERROR, getAuthCookieNames } from '@groupher/contracts/auth'
import { exportJWK, generateKeyPair } from 'jose'
import { afterEach, describe, expect, it, vi } from 'vitest'

import {
  ACCESS_TOKEN_MAX_AGE,
  BROWSER_SESSION_MAX_AGE,
  BROWSER_SESSION_USER_AGENT_MAX_LENGTH,
  buildAuthConfig,
  buildPhoenixTokenCookie,
  buildSignedInHintCookie,
  createAuthRequestHandler,
  normalizePhoenixErrorCode,
  PhoenixBrowserSessionError,
  OauthRegistrationRequired,
  refreshBrowserSession,
  toCanonicalAuthRequest,
  useSecureCookies,
} from './auth'

const browserSession = {
  accessExpiresAt: new Date(Date.now() + ACCESS_TOKEN_MAX_AGE * 1000).toISOString(),
  accessToken: 'phoenix-token',
  browserSessionRef: 'bs_test',
  sessionAbsoluteExpiresAt: new Date(Date.now() + BROWSER_SESSION_MAX_AGE * 1000).toISOString(),
}

describe('Auth core integration', () => {
  afterEach(() => {
    vi.unstubAllGlobals()
    vi.unstubAllEnvs()
  })

  it('preserves the MCP resume URL in the existing Auth.js sign-in form', async () => {
    const authOrigin = 'https://auth.groupher.localhost'
    const callback = 'https://mcp.groupher.localhost/authorize/resume?state=bound-handle'
    vi.stubEnv('AUTH_URL', authOrigin)
    vi.stubEnv('AUTH_COOKIE_DOMAIN', '.groupher.localhost')
    vi.stubEnv('NEXTAUTH_SECRET', 'local-auth-js-sign-in-test-secret')
    const handler = createAuthRequestHandler({
      providers: [GitHub({ clientId: 'local', clientSecret: 'local' })],
    })
    const signIn = new URL('/api/auth/signin', authOrigin)
    signIn.searchParams.set('callbackUrl', callback)
    const response = await handler(new Request(signIn))
    expect(response.status).toBe(200)
    expect(await response.text()).toContain(`name="callbackUrl" value="${callback}"`)
  })

  it('preserves Phoenix browser-session machine error codes', async () => {
    const clientSecret = 'auth-test-secret'
    const { privateKey } = await generateKeyPair('RS256', { extractable: true })
    const signingJwk = { ...(await exportJWK(privateKey)), alg: 'RS256', kid: 'auth-test-key' }
    vi.stubEnv('SERVICE_AUTH_CLIENT_ID', 'auth-test')
    vi.stubEnv('SERVICE_AUTH_CLIENT_SECRET', clientSecret)
    vi.stubEnv('SERVICE_AUTH_TOKEN_ENDPOINT', 'https://auth.test/oauth2/token')
    vi.stubEnv('SERVICE_AUTH_ISSUER', 'https://auth.test')
    vi.stubEnv(
      'SERVICE_AUTH_RESOURCES_JSON',
      JSON.stringify({ 'https://api.groupher.com/auth': 'phoenix:auth-api' }),
    )
    vi.stubEnv(
      'SERVICE_AUTH_CLIENTS_JSON',
      JSON.stringify([
        {
          allowedAudiences: ['phoenix:auth-api'],
          allowedScopes: ['auth:session:refresh'],
          clientId: 'auth-test',
          clientRef: 'auth-test-client',
          credentialHashes: [`sha256:${createHash('sha256').update(clientSecret).digest('hex')}`],
          serviceName: 'auth',
          status: 'active',
        },
      ]),
    )
    vi.stubEnv('SERVICE_AUTH_SIGNING_JWK', JSON.stringify(signingJwk))
    vi.stubGlobal(
      'fetch',
      vi.fn(async () =>
        Response.json({
          errors: [
            {
              extensions: { code: AUTH_ERROR.SESSION_REVOKED },
              message: 'Browser Session revoked.',
            },
          ],
        }),
      ),
    )

    await expect(refreshBrowserSession('bs_revoked')).rejects.toMatchObject({
      code: AUTH_ERROR.SESSION_REVOKED,
      name: 'PhoenixBrowserSessionError',
    } satisfies Partial<PhoenixBrowserSessionError>)
    expect(fetch).toHaveBeenCalledTimes(1)
  })

  it.each([
    [4018, AUTH_ERROR.SERVICE_TOKEN_INVALID],
    [4019, AUTH_ERROR.SERVICE_TOKEN_INVALID],
    [4020, AUTH_ERROR.SERVICE_TOKEN_INVALID],
    [4021, AUTH_ERROR.SERVICE_JWKS_UNAVAILABLE],
    [4022, AUTH_ERROR.SERVICE_TOKEN_INVALID],
  ] as const)('normalizes unambiguous legacy Phoenix code %i', (code, expected) => {
    expect(normalizePhoenixErrorCode(code)).toBe(expected)
  })

  it.each([4017, 4023, 4102])('does not guess the meaning of legacy Phoenix code %i', (code) => {
    expect(normalizePhoenixErrorCode(code)).toBeUndefined()
  })

  it('reads the unlink mutation result returned by Phoenix', async () => {
    vi.resetModules()
    const secret = 'auth-test-secret'
    const { privateKey } = await generateKeyPair('RS256', { extractable: true })
    const signingJwk = { ...(await exportJWK(privateKey)), alg: 'RS256', kid: 'auth-test-key' }
    vi.stubEnv('SERVICE_AUTH_CLIENT_ID', 'auth-test')
    vi.stubEnv('SERVICE_AUTH_CLIENT_SECRET', secret)
    vi.stubEnv('SERVICE_AUTH_ISSUER', 'https://auth.test')
    vi.stubEnv(
      'SERVICE_AUTH_RESOURCES_JSON',
      JSON.stringify({ 'https://api.groupher.com/auth': 'phoenix:auth-api' }),
    )
    vi.stubEnv(
      'SERVICE_AUTH_CLIENTS_JSON',
      JSON.stringify([
        {
          allowedAudiences: ['phoenix:auth-api'],
          allowedScopes: ['auth:oauth:unlink'],
          clientId: 'auth-test',
          clientRef: 'auth-test-client',
          credentialHashes: [`sha256:${createHash('sha256').update(secret).digest('hex')}`],
          serviceName: 'auth',
          status: 'active',
        },
      ]),
    )
    vi.stubEnv('SERVICE_AUTH_SIGNING_JWK', JSON.stringify(signingJwk))
    vi.stubGlobal(
      'fetch',
      vi.fn(async () =>
        Response.json({
          data: {
            unlinkOauthIdentity: { entries: [{ provider: 'github', publicRef: 'remaining' }] },
          },
        }),
      ),
    )
    const { unlinkOauthIdentity } = await import('./auth')
    await expect(unlinkOauthIdentity('user-token', 'removed')).resolves.toEqual([
      { provider: 'github', publicRef: 'remaining' },
    ])
  })

  it('normalizes internal Hono requests to the canonical OAuth origin', () => {
    const request = toCanonicalAuthRequest(
      new Request('http://127.0.0.1:3004/api/auth/callback/github?code=abc'),
    )

    expect(request.url).toBe('https://auth.groupher.localhost/api/auth/callback/github?code=abc')
  })

  it('keeps the Phoenix token out of the Auth.js Session payload', async () => {
    const onPhoenixSignin = vi.fn()
    const exchangeIdentity = vi.fn(async () => browserSession)
    const config = buildAuthConfig({ onPhoenixSignin, signinOauth: exchangeIdentity })
    const jwt = config.callbacks?.jwt
    if (!jwt) throw new Error('JWT callback is required.')

    const token = { name: 'octocat' }
    const result = await jwt({
      token,
      account: {
        provider: 'github',
        providerAccountId: '42',
        type: 'oauth',
      },
      profile: {
        id: '42',
        login: 'octocat',
        name: 'The Octocat',
      },
      trigger: 'signIn',
      user: {
        id: '42',
      },
    })

    expect(result).not.toBe(token)
    expect(result).not.toHaveProperty('auth.token')
    expect(result).toMatchObject({
      browserSessionRef: 'bs_test',
      sessionAbsoluteExpiresAt: browserSession.sessionAbsoluteExpiresAt,
    })
    expect(onPhoenixSignin).toHaveBeenCalledWith(browserSession)
  })

  it('serializes the canonical Phoenix token cookie', () => {
    expect(buildPhoenixTokenCookie('phoenix-token')).toContain('groupher-auth.token=phoenix-token')
    expect(buildPhoenixTokenCookie('phoenix-token')).toContain('HttpOnly')
  })

  it('passes the verified Linux DO identity to Phoenix', async () => {
    const exchangeIdentity = vi.fn(async () => browserSession)
    const jwt = buildAuthConfig({ signinOauth: exchangeIdentity }).callbacks?.jwt
    if (!jwt) throw new Error('JWT callback is required.')

    await jwt({
      token: {},
      account: { provider: 'linuxdo', providerAccountId: '123', type: 'oauth' },
      profile: { id: '123', username: 'alice', name: 'Alice' },
      trigger: 'signIn',
      user: { id: '123' },
    })

    expect(exchangeIdentity).toHaveBeenCalledWith({
      provider: 'linuxdo',
      providerId: '123',
      login: 'alice',
      nickname: 'Alice',
      avatar: undefined,
    })
  })

  it('rejects unknown providers instead of interpreting them as GitHub', async () => {
    const exchangeIdentity = vi.fn(async () => browserSession)
    const jwt = buildAuthConfig({ signinOauth: exchangeIdentity }).callbacks?.jwt
    if (!jwt) throw new Error('JWT callback is required.')
    await expect(
      jwt({
        token: {},
        account: { provider: 'unknown', providerAccountId: '123', type: 'oauth' },
        profile: { id: '123', login: 'alice' },
        trigger: 'signIn',
        user: { id: '123' },
      }),
    ).rejects.toThrow('Unsupported OAuth provider')
    expect(exchangeIdentity).not.toHaveBeenCalled()
  })

  it('serializes a readable signed-in hint cookie without exposing the token', () => {
    const cookie = buildSignedInHintCookie()

    expect(cookie).toContain('groupher-auth.signed-in=1')
    expect(cookie).not.toContain('HttpOnly')
  })

  it('adds the Phoenix token only after Auth.js issues its Session cookie', async () => {
    const authCore = vi.fn(
      async (_request: Request, config: ReturnType<typeof buildAuthConfig>) => {
        const jwt = config.callbacks?.jwt
        if (!jwt) throw new Error('JWT callback is required.')
        await jwt({
          token: { name: 'octocat' },
          account: {
            provider: 'github',
            providerAccountId: '42',
            type: 'oauth',
          },
          profile: {
            id: '42',
            login: 'octocat',
          },
          trigger: 'signIn',
          user: { id: '42' },
        })

        return new Response(null, {
          headers: {
            'set-cookie': '__Host-groupher-auth.session-token=auth-session; Path=/; Secure',
          },
          status: 302,
        })
      },
    )
    const handler = createAuthRequestHandler({
      authCore,
      signinOauth: async () => browserSession,
    })

    const response = await handler(new Request('http://127.0.0.1:3004/api/auth/callback/github'))
    const cookie = response.headers.get('set-cookie') || ''

    expect(cookie).toContain('__Host-groupher-auth.session-token=auth-session')
    expect(cookie).toContain('groupher-auth.token=phoenix-token')
    expect(cookie).toContain('groupher-auth.signed-in=1')
  })

  it.each([
    [
      'https://community.groupher.localhost/home/post?sort=latest#comments',
      'https://community.groupher.localhost/home/post?sort=latest&oauthRegistration=required#comments',
    ],
    [
      `https://mcp.groupher.localhost/authorize/resume?state=${'a'.repeat(43)}`,
      'https://community.groupher.localhost/home/post?oauthRegistration=required',
    ],
  ])(
    'sends first-time login from %s to the registration page without clearing the session',
    async (returnTo, expected) => {
      vi.stubEnv('AUTH_URL', 'https://auth.groupher.localhost')
      vi.stubEnv('AUTH_COOKIE_DOMAIN', '.groupher.localhost')
      const handler = createAuthRequestHandler({
        authCore: async (_request, config) => {
          try {
            await config.callbacks!.jwt!({
              token: {},
              account: { provider: 'github', providerAccountId: '42', type: 'oauth' },
              profile: { id: '42', login: 'alice' },
              trigger: 'signIn',
              user: { id: '42' },
            })
          } catch {
            return new Response(null, {
              status: 302,
              headers: { 'set-cookie': '__Host-groupher-auth.session-token=; Max-Age=0' },
            })
          }
          throw new Error('Expected registration to interrupt sign-in')
        },
        signinOauth: async () => {
          throw new OauthRegistrationRequired('flow-ref', 'alice')
        },
      })
      const response = await handler(
        new Request('https://auth.groupher.localhost/api/auth/callback/github', {
          headers: {
            cookie: `${getAuthCookieNames(useSecureCookies).callbackUrl}=${encodeURIComponent(returnTo)}`,
          },
        }),
      )
      expect(response.status).toBe(303)
      expect(response.headers.get('location')).toBe(expected)
      expect(response.headers.get('set-cookie')).toContain('groupher-auth.registration=flow-ref')
      expect(response.headers.get('set-cookie')).not.toContain('session-token')
    },
  )

  it('does not create a half-login state when Auth.js fails to issue a Session', async () => {
    const revokeBrowserSession = vi.fn(async () => undefined)
    const authCore = vi.fn(
      async (_request: Request, config: ReturnType<typeof buildAuthConfig>) => {
        const jwt = config.callbacks?.jwt
        if (!jwt) throw new Error('JWT callback is required.')
        await jwt({
          token: { name: 'octocat' },
          account: {
            provider: 'github',
            providerAccountId: '42',
            type: 'oauth',
          },
          profile: {
            id: '42',
            login: 'octocat',
          },
          trigger: 'signIn',
          user: { id: '42' },
        })

        return Response.redirect('https://groupher.localhost/api/auth/error')
      },
    )
    const handler = createAuthRequestHandler({
      authCore,
      revokeBrowserSession,
      signinOauth: async () => browserSession,
    })

    const response = await handler(new Request('http://127.0.0.1:3004/api/auth/callback/github'))

    expect(response.headers.get('set-cookie')).toBeNull()
    expect(revokeBrowserSession).toHaveBeenCalledWith(browserSession.browserSessionRef)
  })

  it('bounds persisted user-agent metadata to the browser-session column length', async () => {
    const signin = vi.fn(
      async (_provider: Record<string, unknown>, metadata?: { userAgentSummary?: string }) => {
        void metadata
        return browserSession
      },
    )
    const authCore = vi.fn(
      async (_request: Request, config: ReturnType<typeof buildAuthConfig>) => {
        const jwt = config.callbacks?.jwt
        if (!jwt) throw new Error('JWT callback is required.')
        await jwt({
          token: { name: 'octocat' },
          account: { provider: 'github', providerAccountId: '42', type: 'oauth' },
          profile: { id: '42', login: 'octocat' },
          trigger: 'signIn',
          user: { id: '42' },
        })
        return new Response(null, {
          headers: {
            'set-cookie': '__Host-groupher-auth.session-token=auth-session; Path=/; Secure',
          },
          status: 302,
        })
      },
    )
    const handler = createAuthRequestHandler({ authCore, signinOauth: signin })

    await handler(
      new Request('http://127.0.0.1:3004/api/auth/callback/github', {
        headers: { 'user-agent': 'u'.repeat(BROWSER_SESSION_USER_AGENT_MAX_LENGTH + 100) },
      }),
    )

    const metadata = signin.mock.calls[0]?.[1]
    expect(metadata?.userAgentSummary).toHaveLength(BROWSER_SESSION_USER_AGENT_MAX_LENGTH)
  })
})
