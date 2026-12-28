/** The registered public clients authenticate with one form client_id. The Provider
 * still verifies ownership, PKCE and the token. Never derive routing from token bytes. */
export interface TokenEnvironment {
  MCP_TOKENS: {
    getByName(name: string): { fetch(request: Request): Promise<Response> }
  }
}

export async function routeToken(request: Request, env: TokenEnvironment) {
  const form = await request
    .clone()
    .formData()
    .catch(() => null)
  const ids = form?.getAll('client_id')
  const client = ids?.[0]
  if (
    ids?.length !== 1 ||
    typeof client !== 'string' ||
    !client ||
    request.headers.has('Authorization')
  ) {
    return Response.json(
      { error: 'invalid_request' },
      { status: 400, headers: { 'Cache-Control': 'no-store' } },
    )
  }
  return env.MCP_TOKENS.getByName(client).fetch(request)
}

const entryQuotaPath = '/_internal/mcp/entry-quota'

export function chargeMcpEntry(env: TokenEnvironment, credentialId: string, limit: number) {
  return env.MCP_TOKENS.getByName(`mcp-entry:${credentialId}`).fetch(
    new Request(`https://internal.invalid${entryQuotaPath}`, {
      method: 'POST',
      body: String(limit),
    }),
  )
}

export interface TokenState {
  storage?: {
    get<T>(key: string): Promise<T | undefined>
    put<T>(key: string, value: T): Promise<void>
  }
  blockConcurrencyWhile<T>(run: () => Promise<T>): Promise<T>
}

/** One Durable Object per client. Hold the input gate through the Provider's last KV write. */
export function tokenCoordinator<Env>(
  handle: (request: Request, env: Env, state: TokenState) => Promise<Response>,
) {
  return class {
    constructor(
      readonly state: TokenState,
      readonly env: Env,
    ) {}
    fetch(request: Request) {
      return this.state.blockConcurrencyWhile(async () => {
        if (new URL(request.url).pathname !== entryQuotaPath) {
          return handle(request, this.env, this.state)
        }

        const limit = Number(await request.text())
        const storage = this.state.storage
        if (!storage || !Number.isSafeInteger(limit) || limit < 1) {
          return new Response(null, { status: 503 })
        }

        const second = Math.floor(Date.now() / 1000)
        const window = Math.floor(second / 60)
        const key = 'mcp-entry-window'
        const previous = await storage.get<{ window: number; used: number }>(key)
        const used = previous?.window === window ? previous.used : 0
        if (used >= limit) {
          return new Response('MCP entry quota exhausted', {
            status: 429,
            headers: { 'Retry-After': String(60 - (second % 60)), 'Cache-Control': 'no-store' },
          })
        }
        await storage.put(key, { window, used: used + 1 })
        return new Response(null, { status: 204 })
      })
    }
  }
}
