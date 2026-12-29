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

export interface TokenState {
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
      return this.state.blockConcurrencyWhile(() => handle(request, this.env, this.state))
    }
  }
}
