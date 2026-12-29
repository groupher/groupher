import { exportJWK, generateKeyPair, SignJWT } from 'jose'
import { expect, it, vi } from 'vitest'

// Only replace the OAuth boundary; the Worker configuration, health JWT verification,
// SDK tool invocation and observation pipeline remain the production implementations.
vi.mock('./oauth.ts', async () => {
  const { executeMcpRequest } = await import('./http.ts')
  const { createGraphqlClient } = await import('./client.ts')
  return {
    createMcpOAuthWorker: (options: {
      insights?: {
        begin?: (id: string, at: string) => void
        deliverCalls: (calls: unknown[]) => Promise<void>
      }
    }) => ({
      fetch: async (request: Request) =>
        executeMcpRequest(
          request,
          createGraphqlClient({
            endpoint: 'https://business.example/mcp/graphql',
            token: 'fixture',
            fetchImpl: async () =>
              Response.json({
                data: { analysisTrendPages: { status: 'ok', items: [], values: [] } },
              }),
          }),
          options.insights
            ? {
                begin: options.insights.begin,
                collect: (calls) => {
                  void options.insights?.deliverCalls([...calls])
                },
              }
            : undefined,
        ),
    }),
  }
})

it('disabled insights keeps a real SDK tool result but authenticated health never proves coverage', async () => {
  const { default: worker } = await import('./worker.ts')
  const proof = await generateKeyPair('ES256', { extractable: true })
  const signer = await generateKeyPair('RS256', { extractable: true })
  const publicKey = await exportJWK(signer.publicKey)
  const token = await new SignJWT({ scope: 'mcp:health:read' })
    .setProtectedHeader({ alg: 'RS256', typ: 'service_access+jwt', kid: 'health' })
    .setSubject('service:phoenix')
    .setIssuer('https://auth.example')
    .setAudience('mcp:monitor-health')
    .setJti(crypto.randomUUID())
    .setIssuedAt()
    .setExpirationTime('5m')
    .sign(signer.privateKey)
  vi.stubGlobal(
    'fetch',
    vi.fn(async () => Response.json({ keys: [{ ...publicKey, kid: 'health', alg: 'RS256' }] })),
  )
  const env = {
    MCP_RESOURCE: 'https://mcp.example/',
    MCP_AUTH_SIGN_IN_URL: 'https://auth.example/api/auth/signin',
    MCP_PROOF_PRIVATE_JWK: JSON.stringify(await exportJWK(proof.privateKey)),
    MCP_INSIGHTS_ENABLED: 'false',
    PHOENIX_BROWSER_GRAPHQL: 'https://business.example/graphql',
    PHOENIX_MCP_GRAPHQL: 'https://business.example/mcp/graphql',
    SERVICE_AUTH_TOKEN_ENDPOINT: 'https://auth.example/oauth2/token',
    SERVICE_AUTH_CLIENT_ID: 'mcp',
    SERVICE_AUTH_CLIENT_SECRET: 'fixture',
    SERVICE_AUTH_ISSUER: 'https://auth.example',
    SERVICE_AUTH_JWKS_URL: 'https://auth.example/jwks',
    OAUTH_KV: {},
    MCP_TOKENS: {},
  }
  try {
    const enabledBefore = await worker.fetch(
      new Request('https://mcp.example/_internal/monitor/producer-health', {
        headers: { Authorization: `Bearer ${token}` },
      }),
      { ...env, MCP_INSIGHTS_ENABLED: 'true' } as never,
      {} as never,
    )
    expect(enabledBefore.status).toBe(200)
    const previous = (await enabledBefore.json()) as { producer_id: string; state: string }
    expect(previous.state).toBe('healthy')
    const request = new Request('https://mcp.example/', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Accept: 'application/json, text/event-stream',
      },
      body: JSON.stringify({
        jsonrpc: '2.0',
        id: 1,
        method: 'tools/call',
        params: {
          name: 'analysis_trend_pages',
          arguments: { community: 'home', dimension: 'PATH', selection: 'status items { value }', days: 7 },
        },
      }),
    })
    const result = await worker.fetch(request, env as never, {} as never)
    expect(result.status).toBe(200)
    expect(await result.json()).toMatchObject({ result: { content: [{ type: 'text' }] } })
    const health = await worker.fetch(
      new Request('https://mcp.example/_internal/monitor/producer-health', {
        headers: { Authorization: `Bearer ${token}` },
      }),
      env as never,
      {} as never,
    )
    expect(health.status).toBe(200)
    const body = (await health.json()) as {
      state: string
      confirmed_until: string
      started_at: string
    }
    expect(body.state).toBe('unverified')
    expect(body.confirmed_until).toBe(body.started_at)
    const unauthenticated = await worker.fetch(
      new Request('https://mcp.example/_internal/monitor/producer-health'),
      env as never,
      {} as never,
    )
    expect(unauthenticated.status).toBe(401)
    const enabledAfter = await worker.fetch(
      new Request('https://mcp.example/_internal/monitor/producer-health', {
        headers: { Authorization: `Bearer ${token}` },
      }),
      { ...env, MCP_INSIGHTS_ENABLED: 'true' } as never,
      {} as never,
    )
    const restarted = (await enabledAfter.json()) as { producer_id: string; state: string }
    expect(restarted.state).toBe('healthy')
    expect(restarted.producer_id).not.toBe(previous.producer_id)
  } finally {
    vi.unstubAllGlobals()
  }
})
