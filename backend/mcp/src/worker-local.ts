import { mcpRequestId } from './client.ts'
import { tokenCoordinator } from './token-endpoint.ts'
import worker, { configuredWorker } from './worker.ts'

type WorkerEnv = Parameters<typeof worker.fetch>[1]
type LocalEnv = Omit<WorkerEnv, 'MCP_PROOF_PRIVATE_JWK'> & {
  MCP_PROOF_PRIVATE_JWK_B64: string
  MCP_LOCAL_PROVISION_TOKEN: string
}

async function registerClient(request: Request, env: WorkerEnv, token: string) {
  if (
    request.method !== 'POST' ||
    request.headers.has('Origin') ||
    !token ||
    request.headers.get('Authorization') !== `Bearer ${token}`
  ) {
    return new Response(null, { status: 404 })
  }

  const input = (await request.json().catch(() => null)) as {
    name?: unknown
    redirectUri?: unknown
  } | null
  const redirect = typeof input?.redirectUri === 'string' ? URL.parse(input.redirectUri) : null
  if (
    typeof input?.name !== 'string' ||
    input.name.trim().length === 0 ||
    input.name.length > 80 ||
    !redirect ||
    redirect.protocol !== 'http:' ||
    redirect.hostname !== '127.0.0.1' ||
    !redirect.port ||
    redirect.username ||
    redirect.password ||
    redirect.search ||
    redirect.hash
  ) {
    return Response.json(
      { error: 'Expected a client name and a fixed HTTP loopback callback.' },
      { status: 400 },
    )
  }

  const client = await configuredWorker(env).registerClient(env, input.name, redirect.href)
  return Response.json({ clientId: client.clientId, redirectUri: redirect.href }, { status: 201 })
}

function bindingsFor(env: LocalEnv) {
  const { MCP_PROOF_PRIVATE_JWK_B64, MCP_LOCAL_PROVISION_TOKEN, ...bindings } = env
  return { ...bindings, MCP_PROOF_PRIVATE_JWK: atob(MCP_PROOF_PRIVATE_JWK_B64) }
}

export const McpTokens = tokenCoordinator<LocalEnv>((request, env, state) => {
  const bindings = bindingsFor(env)
  return configuredWorker(bindings, mcpRequestId(request)).processToken(request, bindings, state)
})

export default {
  fetch(request: Request, env: LocalEnv, context: Parameters<typeof worker.fetch>[2]) {
    const requestUrl = new URL(request.url)
    const path = requestUrl.pathname
    if (request.method === 'GET' && path === '/health') {
      return Response.json({ status: 'ok' })
    }
    const workerEnv = bindingsFor(env)
    if (path === '/_local/mcp/clients') {
      return registerClient(request, workerEnv, env.MCP_LOCAL_PROVISION_TOKEN)
    }
    // Portless terminates HTTPS before forwarding to the local Vite listener.
    // Only restore HTTPS for the configured MCP host.
    const resource = new URL(env.MCP_RESOURCE)
    if (requestUrl.protocol === 'http:' && requestUrl.host === resource.host) {
      requestUrl.protocol = resource.protocol
      request = new Request(requestUrl, request)
    }
    return worker.fetch(request, workerEnv, context)
  },
}
